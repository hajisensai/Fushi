// 在真 Chrome 里用真 WebUI 的上传页传几个文件（BUG-6853）：页面由 Dart 测试起的 AdminServer 提供。
// 结果（每个文件那一行的状态文字）打成一行 JSON 交回 Dart 断言。
import fs from 'node:fs';
import { launchChromeDriver } from '../../../../tool/reader_pitch_headless/cdp_client.mjs';

const { url, token, library, files } = JSON.parse(fs.readFileSync(0, 'utf8'));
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

try {
  await driver.navigate(url);
  await run(`fetch('/login',{method:'POST',body:new URLSearchParams({token:${js(token)}})}).then(()=>1)`);
  await driver.navigate('about:blank');
  await driver.navigate(url + '#upload');
  await until(`document.getElementById('up-lib').value===${js(library)}`, 'library list');
  await run(`(()=>{
    const dt=new DataTransfer();
    for(const [name,text] of ${js(Object.entries(files))}) dt.items.add(new File([text], name));
    document.getElementById('up-files').files=dt.files;
    document.getElementById('btn-up').click(); return 1;})()`);
  await until(`document.querySelectorAll('#up-list .st').length===${Object.keys(files).length} && !document.getElementById('btn-up').disabled`, 'upload finished');
  console.log(js(await run(`Object.fromEntries(Array.from(document.querySelectorAll('#up-list .setting-row')).map(r=>[r.querySelector('strong').textContent, r.querySelector('.st').textContent]))`)));
} catch (e) {
  console.error(e.stack || String(e));
  process.exitCode = 1;
} finally {
  driver.close();
}
