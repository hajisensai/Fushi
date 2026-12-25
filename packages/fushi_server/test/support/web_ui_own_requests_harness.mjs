// 真 Chrome 里把 WebUI 各页走一遍，再各做一次写操作（BUG-6489）：请求经 Dart 测试起的反代转发并记下请求头，
// 断言在 Dart 那边。
import fs from 'node:fs';
import { launchChromeDriver } from '../../../../tool/reader_pitch_headless/cdp_client.mjs';

const { url, token, library } = JSON.parse(fs.readFileSync(0, 'utf8'));
const js = JSON.stringify;
const driver = await launchChromeDriver();
const run = (expr) => driver.evalHere(expr);
async function until(expr, what) {
  const deadline = Date.now() + 15000;
  while (!(await run(expr).catch(() => false))) {
    if (Date.now() > deadline) throw new Error('timed out: ' + what);
    await new Promise((r) => setTimeout(r, 50));
  }
}
const pick = (input, files) => `(()=>{ const dt=new DataTransfer(); for(const [n,t] of ${js(files)}) dt.items.add(new File([t],n)); document.querySelector('${input}').files=dt.files; return 1; })()`;

try {
  await driver.navigate(url);
  await run(`(document.querySelector('input[name=token]').value=${js(token)}, document.forms[0].submit(), 1)`);
  await until(`typeof post === 'function'`, 'WebUI after sign-in');
  await run(`post('libraries', {path:${js(library)}, kind:'video', id:'v'}).then(()=>1)`);
  const pages = await run(`navButtons.map(b=>b.dataset.s)`);
  for (const s of pages) {
    await until('!busy', 'idle before ' + s);
    await run(`(go(${js(s)}, true), 1)`);
    await until('!busy', 'page ' + s);
  }
  await run(`(go('upload', true), 1)`);
  await until(`document.getElementById('up-lib').value==='v'`, 'library list');
  await run(pick('#up-files', [['a.mkv', 'hello'], ['empty.mkv', '']]));
  await run(`(document.getElementById('btn-up').click(), 1)`);
  await until(`document.querySelectorAll('#up-list .st').length===2 && !document.getElementById('btn-up').disabled`, 'upload');
  await run(pick('#dict-file', [['broken.zip', 'not a zip']]));
  await run(`(document.getElementById('btn-dict-up').click(), 1)`);
  await until(`document.getElementById('btn-dict-up').disabled===false && document.getElementById('dict-up-state').textContent!==''`, 'dictionary import');
  await run(`(document.querySelector('#logout-form button').click(), 1)`);
  await until(`!!document.querySelector('form[action="/login"]')`, 'login page after sign-out');
  console.log(js({ pages: pages.length }));
} catch (e) {
  console.error(e.stack || String(e));
  process.exitCode = 1;
} finally {
  driver.close();
}
