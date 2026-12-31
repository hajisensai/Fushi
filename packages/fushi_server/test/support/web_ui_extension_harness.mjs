// 在真 Chrome 里操作真 WebUI 的「配对 › 连接浏览器扩展」：页面由 Dart 测试起的 AdminServer 提供，
// 扩展那一侧的请求由 node 直接打互联端口。结果打成一行 JSON 交回 Dart 断言。
import fs from 'node:fs';
import path from 'node:path';
import { launchChromeDriver } from '../../../../tool/reader_pitch_headless/cdp_client.mjs';

const { url, token, status, shots } = JSON.parse(fs.readFileSync(0, 'utf8'));
const driver = await launchChromeDriver();
const run = (expr) => driver.evalHere(expr);
const js = JSON.stringify;

async function until(expr, what) {
  const deadline = Date.now() + 15000;
  while (!(await run(expr).catch(() => false))) {
    if (Date.now() > deadline) throw new Error('timed out: ' + what);
    await new Promise((r) => setTimeout(r, 50));
  }
}
const click = (sel) => run(`(document.querySelector(${js(sel)}).click(), 1)`);
// 扩展拿 [t] 问 status，回状态码。
const ask = async (t) => (await fetch(status, {
  method: 'POST',
  headers: { Authorization: 'Basic ' + Buffer.from('fushi:' + t).toString('base64'), 'Content-Type': 'application/json' },
  body: '{}',
})).status;
async function shot(name) {
  if (!shots) return;
  const r = await driver.send('Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync(path.join(shots, name + '.png'), Buffer.from(r.data, 'base64'));
}
async function open() {
  await driver.navigate('about:blank');
  await driver.navigate(url + '#pairing');
  await until(`!!document.querySelector('#ext-address input')`, 'extension address');
  await until(`!document.querySelector('#ext-tokens .skeleton')`, 'token list');
  // 剪贴板在无头 Chrome 里要授权：接管它，记下复制了什么。
  await run(`(navigator.clipboard.writeText = async (t)=>{ window.__copied = t; }, 1)`);
}
const poll = async () => {
  await until('!busy', 'idle');
  await run('refresh().then(()=>1)');
  await until('!busy', 'poll');
};
const names = () => run(`Array.from(document.querySelectorAll('#ext-tokens .setting-copy strong')).map(e=>e.textContent)`);

const out = {};
try {
  await driver.send('Emulation.setDeviceMetricsOverride', { width: 1200, height: 1500, deviceScaleFactor: 1, mobile: false });
  await driver.navigate(url);
  await run(`fetch('/login',{method:'POST',body:new URLSearchParams({token:${js(token)}})}).then(()=>1)`);
  await open();
  out.address = await run(`document.querySelector('#ext-address input').value`);
  await click('#ext-address [data-copy]');
  await until('!!window.__copied', 'address copied');
  out.copiedAddress = await run('window.__copied');

  // 签一枚，名字里带标签字符；回车等同点按钮。
  await run(`(document.getElementById('ext-name').value='<b>Chrome</b>', document.getElementById('ext-form').requestSubmit(), 1)`);
  await until(`!document.getElementById('ext-issued').hidden`, 'issued token');
  out.token = await run(`document.querySelector('#ext-issued input').value`);
  out.issuedStatus = await ask(out.token);
  await run('(window.__copied=null, 1)');
  await click('#ext-issued [data-copy]');
  await until('!!window.__copied', 'token copied');
  out.copiedToken = await run('window.__copied');
  await until(`document.querySelectorAll('#ext-tokens [data-ext-revoke]').length===1`, 'token row');
  await run(`(document.getElementById('ext-connect').previousElementSibling.scrollIntoView(), 1)`);
  await new Promise((r) => setTimeout(r, 700));
  await shot('issued');

  // 轮询不冲掉正在填的名字、显示着的 token 和按钮焦点。
  await run(`(document.getElementById('ext-name').value='typing…', window.__btn=document.querySelector('#ext-address [data-copy]'), window.__btn.focus(), 1)`);
  await poll();
  await poll();
  out.nameKept = await run(`document.getElementById('ext-name').value`);
  out.tokenKept = await run(`document.querySelector('#ext-issued input').value===${js(out.token)}`);
  out.focusKept = await run(`document.activeElement===window.__btn && window.__btn.isConnected`);

  // 签发前就发出的那次轮询回来得晚：列表里还没有这一枚，显示着的 token 不能因此收掉。
  await run(`(async()=>{ const real=api; api=async(...a)=>({...await real(...a), tokens:[]}); try { await loadExtensions(); } finally { api=real; } return 1; })()`);
  out.lateListApplied = await names();
  out.tokenKeptAfterLateList = await run(`!document.getElementById('ext-issued').hidden && document.querySelector('#ext-issued input').value===${js(out.token)}`);
  await poll();

  await click('#btn-ext-done');
  const present = `document.documentElement.outerHTML.includes(${js(out.token)}) || Array.from(document.querySelectorAll('input')).some(e=>e.value===${js(out.token)})`;
  out.tokenAfterDone = await run(present);
  await open();
  out.tokenAfterReload = await run(present);
  out.listed = await names();

  // 窄屏：这一块不横向溢出。
  await driver.send('Emulation.setDeviceMetricsOverride', { width: 360, height: 1500, deviceScaleFactor: 1, mobile: false });
  await new Promise((r) => setTimeout(r, 300));
  await run(`(document.getElementById('ext-connect').previousElementSibling.scrollIntoView(), 1)`);
  out.overflow = await run(`(()=>{ const w=document.documentElement.clientWidth; return Array.from(document.querySelectorAll('#ext-connect, #ext-connect *, #ext-tokens, #ext-tokens *')).filter(e=>e.offsetParent!==null && e.getBoundingClientRect().right>w+0.5).map(e=>e.tagName+'#'+e.id+'.'+e.className); })()`);
  await shot('narrow');
  await driver.send('Emulation.setDeviceMetricsOverride', { width: 1200, height: 1500, deviceScaleFactor: 1, mobile: false });

  // 吊销要确认；取消就什么都不做。
  out.issuedAt = await run(`document.querySelector('#ext-tokens .setting-copy small').textContent.replace(/^Issued /,'')`);
  out.revokeLabel = await run(`document.querySelector('#ext-tokens [data-ext-revoke]').getAttribute('aria-label')`);
  await click('#ext-tokens [data-ext-revoke]');
  await until(`document.getElementById('dlg').open`, 'confirm dialog');
  out.revokeAsked = await run(`document.getElementById('dlg-msg').textContent`);
  await click('#dlg-no');
  await new Promise((r) => setTimeout(r, 200));
  out.cancelledStatus = await ask(out.token);
  await click('#ext-tokens [data-ext-revoke]');
  await until(`document.getElementById('dlg').open`, 'confirm dialog');
  await click('#dlg-ok');
  await until(`document.querySelectorAll('#ext-tokens [data-ext-revoke]').length===0`, 'token gone');
  out.revokedStatus = await ask(out.token);
  out.listedAfterRevoke = await names();

  // 刚签的还显示着就把它吊销：那块一起收起，不留一枚已经没用的 token。
  await run(`(document.getElementById('ext-form').requestSubmit(), 1)`);
  await until(`!document.getElementById('ext-issued').hidden && document.querySelectorAll('#ext-tokens [data-ext-revoke]').length===1`, 'second token');
  out.unnamed = await names();
  await click('#ext-tokens [data-ext-revoke]');
  await until(`document.getElementById('dlg').open`, 'confirm dialog');
  await click('#dlg-ok');
  await until(`document.querySelectorAll('#ext-tokens [data-ext-revoke]').length===0`, 'second token gone');
  out.issuedClosedByRevoke = await run(`document.getElementById('ext-issued').hidden && !document.querySelector('#ext-issued input')`);

  // 第一次读就失败（只有扩展那条端点）：骨架换成原因，配对那一块照常；恢复后下一次轮询自己好。
  const { identifier } = await driver.send('Page.addScriptToEvaluateOnNewDocument', {
    source: `window.__fail=true; const real=window.fetch; window.fetch=(u,...a)=>window.__fail && String(u).includes('pairing/extensions') ? Promise.reject(new TypeError('boom')) : real(u,...a);`,
  });
  await driver.navigate('about:blank');
  await driver.navigate(url + '#pairing');
  await until(`document.getElementById('ext-address')?.textContent.includes('boom')`, 'load failure shown');
  await until(`!document.querySelector('#peers .skeleton')`, 'peers loaded');
  out.failedText = await run(`document.getElementById('ext-address').textContent`);
  out.failedSkeletons = await run(`document.querySelectorAll('#ext-address .skeleton, #ext-tokens .skeleton').length`);
  out.peersLoadedAnyway = await run(`!document.querySelector('#peers .skeleton, #pairing-pending .skeleton')`);
  await run(`(document.getElementById('ext-connect').previousElementSibling.scrollIntoView(), 1)`);
  await shot('load-failed');
  await run('(window.__fail=false, 1)');
  await poll();
  out.recoveredAddress = await run(`document.querySelector('#ext-address input')?.value`);
  await driver.send('Page.removeScriptToEvaluateOnNewDocument', { identifier });

  // 各种连接状态：同一个渲染函数，换服务端报的事实。
  const base = { running: true, tls: false, loopbackOnly: false, port: 38765, inContainer: false, publicUrls: [], ignoredUrls: [] };
  const states = {
    down: { ...base, running: false },
    selfSigned: { ...base, tls: true },
    tlsPublic: { ...base, tls: true, publicUrls: ['https://nas.example.com'] },
    plainLan: base,
    plainPublic: { ...base, publicUrls: ['http://nas.local:38765'] },
    container: { ...base, inContainer: true },
    loopbackOnly: { ...base, loopbackOnly: true },
    loopbackTls: { ...base, loopbackOnly: true, tls: true },
    loopbackPublic: { ...base, loopbackOnly: true, tls: true, publicUrls: ['https://nas.example.com'] },
    ignored: { ...base, tls: true, ignoredUrls: [
      { url: 'https://example.com/fushi', reason: 'path' },
      { url: 'http://nas.local', reason: 'plain_http' },
      { url: 'https://192.168.1.20:38765', reason: 'ip_certificate' },
    ] },
  };
  out.cases = {};
  for (const [name, c] of Object.entries(states)) {
    await run(`(extPaint('#ext-address', extAddressHtml(${js(c)})), 1)`);
    out.cases[name] = await run(`({urls:Array.from(document.querySelectorAll('#ext-address input')).map(e=>e.value), text:document.getElementById('ext-address').textContent})`);
    if (name === 'selfSigned' || name === 'ignored') await shot(name);
  }
  out.mining = {};
  for (const [name, m] of Object.entries({
    none: { destination: null, ready: false },
    anki: { destination: 'anki', ready: true },
    ankiSignedOut: { destination: 'anki', ready: false },
    review: { destination: 'review', ready: true },
    upgrading: { destination: 'review', ready: false },
  })) {
    await run(`(extPaint('#ext-mining', extMiningHtml(${js(m)})), 1)`);
    out.mining[name] = await run(`document.getElementById('ext-mining').textContent`);
  }
  await run(`(extPaint('#ext-mining', extMiningHtml({destination:null, ready:false})), 1)`);
  await click('#ext-mining [data-ext-go="anki"]');
  out.wentTo = await run('current');
  out.ankiConnectText = await run(`document.getElementById('srs-ankiconnect').parentElement.textContent`);
  console.log(js(out));
} catch (e) {
  console.error(e.stack || String(e));
  process.exitCode = 1;
} finally {
  driver.close();
}
