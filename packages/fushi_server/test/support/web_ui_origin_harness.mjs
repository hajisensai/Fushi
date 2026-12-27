// 真 Chrome：先在 WebUI 登录，再打开同一台主机另一个端口上的页面，让它用表单和 no-cors fetch 替管理员
// 写设置（BUG-6855）；最后在 WebUI 里正常操作一遍。结果打成一行 JSON 交回 Dart 断言。
import fs from 'node:fs';
import http from 'node:http';
import { launchChromeDriver } from '../../../../tool/reader_pitch_headless/cdp_client.mjs';

const { url, token, evil, good } = JSON.parse(fs.readFileSync(0, 'utf8'));
const js = JSON.stringify;
const evilPage = http.createServer((_, res) => {
  res.setHeader('content-type', 'text/html');
  res.end('<!doctype html><title>other app on this host</title>');
});
await new Promise((r) => evilPage.listen(0, '127.0.0.1', r));
const driver = await launchChromeDriver();
const run = (expr) => driver.evalHere(expr);
async function until(expr, what) {
  const deadline = Date.now() + 15000;
  while (!(await run(expr).catch(() => false))) {
    if (Date.now() > deadline) throw new Error('timed out: ' + what);
    await new Promise((r) => setTimeout(r, 50));
  }
}

const out = {};
try {
  await driver.navigate(url);
  await run(`(document.querySelector('input[name=token]').value=${js(token)}, document.forms[0].submit(), 1)`);
  await until(`!!document.getElementById('page-title')`, 'WebUI after sign-in');
  out.signedIn = true;

  await driver.navigate(`http://127.0.0.1:${evilPage.address().port}/`);
  const body = js({ path: evil, kind: 'video' });
  await run(`fetch(${js(url + 'api/admin/libraries')}, {method:'POST', mode:'no-cors', credentials:'include', headers:{'Content-Type':'text/plain'}, body:${js(body)}}).then(()=>1, ()=>1)`);

  await driver.navigate(url);
  await until(`typeof post === 'function'`, 'WebUI script');
  await run(`post('libraries', {path:${js(good)}, kind:'video'}).then(()=>1)`);
  out.libraries = await run(`api('libraries').then(r=>r.libraries.map(l=>l.path))`);

  await run(`(document.querySelector('#logout-form button, form[action="/logout"] button').click(), 1)`);
  await until(`!!document.querySelector('form[action="/login"]')`, 'login page after sign-out');
  out.signedOut = await run(`fetch('/api/admin/libraries').then(r=>r.status===401)`);
  console.log(js(out));
} catch (e) {
  console.log(js(out));
  console.error(e.stack || String(e));
  process.exitCode = 1;
} finally {
  driver.close();
  evilPage.close();
}
