// 在真 Chrome 里操作真 WebUI 的设置页（BUG-6487）：页面由 Dart 测试起的 AdminServer 提供。
// 「别处改设置」= 直接打同一个 admin API（等同 ctl / AI 助手）。结果打成一行 JSON 交回 Dart 断言。
import fs from 'node:fs';
import { launchChromeDriver } from '../../../../tool/reader_pitch_headless/cdp_client.mjs';

const { url, token } = JSON.parse(fs.readFileSync(0, 'utf8'));
const driver = await launchChromeDriver();
const run = (expr) => driver.evalHere(expr);
const js = JSON.stringify;

async function until(expr, what) {
  const deadline = Date.now() + 15000;
  while (!(await run(expr))) {
    if (Date.now() > deadline) throw new Error('timed out: ' + what);
    await new Promise((r) => setTimeout(r, 50));
  }
}
const elsewhere = (body) => run(`fetch('/api/admin/settings',{method:'PUT',headers:{'Content-Type':'application/json'},body:${js(js(body))}}).then(r=>r.status)`);
const call = (method, path, body) => run(`fetch('/api/admin/${path}',{method:'${method}',headers:{'Content-Type':'application/json'}${body === undefined ? '' : `,body:${js(js(body))}`}}).then(async r=>({status:r.status, ...await r.json()}))`);
const saved = () => run(`fetch('/api/admin/settings').then(r=>r.json())`);
const value = (id) => run(`document.getElementById(${js(id)}).value`);
const type = (id, v) => run(`(()=>{const e=document.getElementById(${js(id)}); e.value=${js(v)}; e.dispatchEvent(new Event('input',{bubbles:true})); return 1;})()`);
const page = (name) => run(`(document.querySelector('.nav-item[data-s="${name}"]').click(), 1)`);
const toastOn = `document.getElementById('toast').classList.contains('is-on')`;
async function click(id) {
  await run(`(document.getElementById('toast').classList.remove('is-on'), document.getElementById(${js(id)}).click(), 1)`);
}
async function clickExpr(expr) {
  await run(`(document.getElementById('toast').classList.remove('is-on'), ${expr}.click(), 1)`);
  await until(toastOn, 'toast');
  await new Promise((r) => setTimeout(r, 300));
}
async function save(id = 'btn-settings-save') {
  await click(id);
  await until(toastOn, 'toast after ' + id);
  // 存成功后会重拉重画，等它画完再继续操作。
  await new Promise((r) => setTimeout(r, 300));
  return run(`document.getElementById('toast').textContent`);
}
async function open() {
  await driver.navigate(url);
  await run(`fetch('/login',{method:'POST',body:new URLSearchParams({token:${js(token)}})}).then(()=>1)`);
  await driver.navigate('about:blank');
  await driver.navigate(url + '#settings');
  await until(`!!document.getElementById('f-port')`, 'settings form');
}

const out = {};
try {
  await open();

  // 页面开着，别处改了两项；回来只改设备名。
  await elsewhere({ scanPrune: false, torrent: { uploadLimitKbps: 77 } });
  await type('f-deviceName', 'renamed');
  await save();
  let s = await saved();
  out.stale = { deviceName: s.deviceName, scanPrune: s.scanPrune, uploadLimitKbps: s.torrent.uploadLimitKbps };

  // 填过再清空。
  await elsewhere({
    ffmpeg: '/opt/ffmpeg', ffprobe: '/opt/ffprobe', onnxruntimeLibrary: '/opt/ort.so',
    torrent: { library: '/opt/bt.so' }, qbittorrent: { url: 'http://qb:8080', username: 'u', password: 'pw' },
  });
  await open();
  const clearable = ['f-ffmpeg', 'f-ffprobe', 'f-onnxruntimeLibrary', 'f-torrent-library', 'f-qbittorrent-url', 'f-qbittorrent-username'];
  out.filled = [];
  for (const id of clearable) out.filled.push(await value(id));
  const qbNote = () => run(`document.getElementById('note-qbittorrent-password').textContent`);
  out.qbNotes = [await qbNote()];
  for (const id of clearable) await type(id, '');
  // 清空地址会真的清掉地址，存着的密码跟着清：提示要先说明。
  out.qbNotes.push(await qbNote());
  await save();
  out.qbPasswordAfterClear = (await saved()).qbittorrent.passwordSet;
  out.cleared = [];
  for (const id of clearable) out.cleared.push(await value(id));

  // 清空数字框 / 必填文本：拦下来，什么都不存。
  const before = await saved();
  out.rejected = {};
  for (const id of ['f-adminPort', 'f-port', 'f-uploadQuotaBytes', 'f-torrent-uploadLimitKbps', 'f-torrent-listen']) {
    const old = await value(id);
    await type(id, '');
    const message = await save();
    out.rejected[id] = { message, unchanged: js(await saved()) === js(before) };
    if (!out.rejected[id].unchanged) { await elsewhere({ port: before.port, adminPort: before.adminPort, uploadQuotaBytes: before.uploadQuotaBytes }); await open(); }
    else await type(id, old);
  }

  // 远程访问 / 字幕来源两张卡片：各有保存键，同样只交改过的项。
  await open();
  await elsewhere({ publicUrls: ['https://nas.example.com'], subtitleProviders: { jimaku: { enabled: false } } });
  await type('rr-relays', 'https://relay.example.com');
  await save('btn-rr-save');
  await run(`(document.querySelector('[data-subs="opensubtitles"] [data-k="username"]').value='me', 1)`);
  await save('btn-subs-save');
  s = await saved();
  out.cards = { publicUrls: s.publicUrls, p2pRelays: s.p2pRelays, username: s.subtitleProviders.opensubtitles.username, jimaku: s.subtitleProviders.jimaku.enabled };

  // 离开再进来：没有未保存的改动就显示最新值；有就保留用户正在改的。
  await page('models');
  await elsewhere({ deviceName: 'from-ctl', publicUrls: ['https://two.example.com'], qbittorrent: { url: 'http://qb:8080', password: 'pw' } });
  await page('settings');
  await until(`document.getElementById('f-deviceName').value==='from-ctl'`, 'reloaded form').then(() => (out.reentered = true), () => (out.reentered = false));
  out.reenteredCard = await value('rr-public');
  await type('f-deviceName', 'typing');
  await page('models');
  await elsewhere({ subtitleLanguage: 'ja', qbittorrent: { url: 'http://qb2:8080', password: 'pw2' } });
  await page('settings');
  await new Promise((r) => setTimeout(r, 500));
  // 地址是别处改的，这边没动：保存不会带上它，密码也就不会被清。
  await type('f-qbittorrent-url', await value('f-qbittorrent-url'));
  out.qbNotes.push(await qbNote());
  out.keptEdit = await value('f-deviceName');
  await save();
  s = await saved();
  out.keptSave = { deviceName: s.deviceName, subtitleLanguage: s.subtitleLanguage, qbittorrent: s.qbittorrent.url, qbPasswordSet: s.qbittorrent.passwordSet };

  // 资源索引器：页面开着时别处加了 B、改了 A 的优先级；页面上改 A 的名字、移除 C、新加 D。
  const row = (name) => `Array.from(document.querySelectorAll('#ri-torznab .ri-row')).find(r=>r.querySelector('[data-k="name"]').value===${js(name)})`;
  const fill = (name, k, v) => run(`(()=>{const e=${row(name)}.querySelector('[data-k="${k}"]'); e.value=${js(v)}; e.dispatchEvent(new Event('input',{bubbles:true})); return 1;})()`);
  const indexers = async () => (await call('GET', 'resource-indexers')).torznab;
  const summary = async () => (await indexers()).map((x) => [x.name, x.priority, x.apiKeySet]);
  const endpoint = (n) => `https://${n}.example.com/api`;
  let list = (await call('PUT', 'resource-indexers', { torznab: [{ name: 'A', endpoint: endpoint('a'), apiKey: 'ka' }, { name: 'C', endpoint: endpoint('c') }] })).torznab;
  await page('subscriptions');
  await until(`!!${row('C')}`, 'indexer rows');
  await call('PUT', 'resource-indexers', { torznab: [{ ...list[0], priority: 7 }, list[1], { name: 'B', endpoint: endpoint('b'), apiKey: 'kb' }] });
  await fill('A', 'name', 'A2');
  await run(`(${row('C')}.querySelector('[data-ri-rm]').click(), document.getElementById('btn-ri-add').click(), 1)`);
  await fill('', 'endpoint', endpoint('d'));
  await fill('', 'name', 'D');
  await save('btn-ri-save');
  out.indexersMerged = await summary();

  // 离开再进来：没改过就显示最新的；改了一半（含空的新行）就留着，保存也只交改过的项。
  await page('models');
  list = await indexers();
  await call('PUT', 'resource-indexers', { torznab: list.map((x) => (x.name === 'B' ? { ...x, name: 'B2' } : x)) });
  await page('subscriptions');
  out.indexersReentered = await until(`!!${row('B2')}`, 'reloaded indexers').then(() => true, () => false);
  await fill('A2', 'name', 'typing');
  await run(`(document.getElementById('btn-ri-add').click(), 1)`);
  await page('models');
  list = await indexers();
  await call('PUT', 'resource-indexers', { torznab: list.map((x) => (x.name === 'A2' ? { ...x, priority: 9 } : x)) });
  await page('subscriptions');
  await new Promise((r) => setTimeout(r, 500));
  out.indexersKept = await run(`!!${row('typing')} && !!${row('')}`);
  if (out.indexersKept) await run(`(${row('')}.querySelector('[data-ri-rm]').click(), 1)`);
  else await fill('A2', 'name', 'typing');
  await save('btn-ri-save');
  out.indexersKeptSave = await summary();

  // 新加的 E 已写入但回应没到页面：改一下再存，仍只有一条。
  await run(`(document.getElementById('btn-ri-add').click(), 1)`);
  await fill('', 'endpoint', endpoint('e'));
  await fill('', 'apiKey', 'ke');
  await fill('', 'name', 'E');
  await run(`(()=>{const real=window.fetch; window.fetch=async(...a)=>{const r=await real(...a); if(a[1]?.method!=='PUT') return r; window.fetch=real; throw new TypeError('response lost');}; return 1;})()`);
  out.indexerLost = await save('btn-ri-save');
  await fill('E', 'priority', '5');
  await save('btn-ri-save');
  out.indexerResent = await summary();

  // BT 站的编辑框也只交改过的项。
  const bt = (sel) => `document.querySelector('#ri-bt .bt-row ${sel}')`;
  await call('PUT', 'resource-indexers/bt-sites/site1', { enabled: false, domains: ['tv'] });
  await run(`(${bt('[data-bt="edit"]')}.click(), ${bt('.bt-edit [data-k="name"]')}.value='Renamed', 1)`);
  await clickExpr(bt('[data-bt="save"]'));
  const site = (await call('GET', 'resource-indexers')).btSites[0];
  out.btSite = { name: site.name, enabled: site.enabled, domains: site.domains };

  // Anki：页面开着时别处换了牌组、改了一个字段的映射；页面上只改标签。
  const ankiSettings = async () => { const s = (await call('GET', 'anki')).settings; return { deck: s.deck, tags: s.tags, ...s.fieldMappings }; };
  await page('anki');
  await until(`!!document.getElementById('anki-tags')`, 'anki form');
  await type('anki-tags', 'mine');
  await call('PUT', 'anki/settings', { deck: 'Mining', fieldMappings: { Word: '{expression}', Meaning: '{sentence}' } });
  await save('btn-anki-save');
  out.ankiMerged = await ankiSettings();
  await page('models');
  await call('PUT', 'anki/settings', { tags: 'from-ctl' });
  await page('anki');
  out.ankiReentered = await until(`document.getElementById('anki-tags').value==='from-ctl'`, 'reloaded anki').then(() => true, () => false);
  await type('anki-tags', 'typing');
  await run(`(document.querySelector('[data-field="Word"]').value='{reading}', 1)`);
  await page('models');
  await call('PUT', 'anki/settings', { deck: 'Default', fieldMappings: { Word: '{expression}', Meaning: '{glossary}' } });
  await page('anki');
  await new Promise((r) => setTimeout(r, 500));
  out.ankiKept = await value('anki-tags');
  await save('btn-anki-save');
  out.ankiKeptSave = await ankiSettings();
  out.ankiUnknownField = (await call('PUT', 'anki/settings', { fieldMappingsPatch: { Gone: 'x' } })).status;

  await page('settings');

  // 关闭 WebUI 要确认：取消不存，确认才存。
  const dialog = `document.getElementById('dlg').open`;
  await type('f-adminPort', '0');
  await click('btn-settings-save');
  await until(`${dialog} || ${toastOn}`, 'dialog or toast');
  out.asked = await run(dialog);
  if (out.asked) {
    await run(`(document.getElementById('dlg-no').click(), 1)`);
    // 等上一个对话框的 close 事件派发完：它会把紧接着打开的下一个当成取消。
    await new Promise((r) => setTimeout(r, 300));
    out.cancelled = (await saved()).adminPort === before.adminPort;
    await click('btn-settings-save');
    await until(dialog, 'dialog again');
    await run(`(document.getElementById('dlg-ok').click(), 1)`);
    await until(toastOn, 'saved toast');
  }
  out.confirmed = (await saved()).adminPort;
  console.log(js(out));
} catch (e) {
  console.log(js(out));
  console.error(e.stack || String(e));
  process.exitCode = 1;
} finally {
  driver.close();
}
