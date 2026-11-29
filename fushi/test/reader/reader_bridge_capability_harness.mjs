// BUG-5635: runs the production reader capability core (document-start script) and the
// production link interceptor in real headless Chrome and drives them with trusted CDP input
// and with the things an EPUB script can do on its own. Payload on stdin (see
// reader_bridge_capability_test.dart): { core, interceptor, secret, linkHandler, keyHandler }.
// `__ORIGIN__` in core / interceptor is replaced with the loopback origin this harness serves.
//
// Exit codes: 0 = all cases passed, 1 = a case failed, 77 = no Chrome.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';

const chromePath = resolveChrome();
if (!chromePath) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const payload = JSON.parse(fs.readFileSync(0, 'utf8'));
const { secret, linkHandler, keyHandler } = payload;

const CHAPTER = `<!doctype html><html><head><meta charset="utf-8"></head><body style="margin:0">
<p id="para" style="position:absolute;left:0;top:0;width:300px;height:40px;margin:0">text</p>
<a id="ext" href="https://example.invalid/x" style="position:absolute;left:0;top:60px;width:200px;height:30px;display:block">ext</a>
<a id="int" href="ch2.xhtml#n" style="position:absolute;left:0;top:110px;width:200px;height:30px;display:block">int</a>
<a id="tel" href="tel:123" style="position:absolute;left:0;top:160px;width:200px;height:30px;display:block">tel</a>
</body></html>`;

const server = http.createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
  res.end(CHAPTER);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const origin = `127.0.0.1:${server.address().port}`;
const core = payload.core.split('__ORIGIN__').join(origin);
const interceptor = payload.interceptor;

// Stands in for the plugin bridge (installed before user scripts, like the plugins do):
// records every call that would reach native.
const FAKE_BRIDGE = `(function(){
  var calls = [];
  Object.defineProperty(window, '__nativeCalls', { value: calls });
  window.flutter_inappwebview = {
    callHandler: function(name) {
      var args = [];
      for (var i = 1; i < arguments.length; i++) args.push(arguments[i] === undefined ? null : JSON.parse(JSON.stringify(arguments[i])));
      calls.push({ name: String(name), args: args });
      return Promise.resolve(null);
    }
  };
})();`;

function getJson(url) {
  return new Promise((resolve, reject) => {
    http
      .get(url, (res) => {
        let b = '';
        res.on('data', (d) => (b += d));
        res.on('end', () => resolve(JSON.parse(b)));
      })
      .on('error', reject);
  });
}

async function launch() {
  const userDir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-capability-chrome-'));
  const proc = spawn(
    chromePath,
    [
      '--headless=new',
      '--disable-gpu',
      '--no-sandbox',
      '--disable-dev-shm-usage',
      `--user-data-dir=${userDir}`,
      '--remote-debugging-port=0',
      '--remote-allow-origins=*',
      '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1',
      '--no-proxy-server',
      '--window-size=800,600',
      'about:blank',
    ],
    { stdio: ['ignore', 'ignore', 'pipe'] },
  );
  const port = await new Promise((resolve, reject) => {
    let log = '';
    const timer = setTimeout(() => reject(new Error('Chrome did not start: ' + log)), 30000);
    proc.stderr.on('data', (d) => {
      log += d;
      const m = log.match(/DevTools listening on ws:\/\/[^:]+:(\d+)\//);
      if (m) {
        clearTimeout(timer);
        resolve(m[1]);
      }
    });
    proc.once('exit', (code) => {
      clearTimeout(timer);
      reject(new Error('Chrome exited (' + code + '): ' + log));
    });
  });
  const targets = await getJson(`http://127.0.0.1:${port}/json`);
  const ws = new WebSocket(targets.find((t) => t.type === 'page').webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });
  let nextId = 0;
  const pending = new Map();
  const events = [];
  ws.addEventListener('message', (m) => {
    const msg = JSON.parse(m.data);
    if (msg.id && pending.has(msg.id)) {
      pending.get(msg.id)(msg);
      pending.delete(msg.id);
    } else {
      events.push(msg);
    }
  });
  const send = (method, params = {}) =>
    new Promise((resolve) => {
      const id = ++nextId;
      pending.set(id, resolve);
      ws.send(JSON.stringify({ id, method, params }));
    });
  await send('Page.enable');
  await send('Runtime.enable');
  return {
    async addInitScript(source) {
      await send('Page.addScriptToEvaluateOnNewDocument', { source });
    },
    async loadUrl(url) {
      events.length = 0;
      await send('Page.navigate', { url });
      const deadline = Date.now() + 8000;
      while (Date.now() < deadline && !events.some((e) => e.method === 'Page.loadEventFired')) {
        await new Promise((r) => setTimeout(r, 20));
      }
    },
    async evaluate(expr) {
      const res = await send('Runtime.evaluate', {
        expression: `Promise.resolve((async () => (${expr}))()).then((v) => JSON.stringify(v === undefined ? null : v))`,
        awaitPromise: true,
        returnByValue: true,
      });
      if (res.result.exceptionDetails) {
        throw new Error('eval exception: ' + JSON.stringify(res.result.exceptionDetails));
      }
      return JSON.parse(res.result.result.value);
    },
    async click(x, y) {
      await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
      for (const type of ['mousePressed', 'mouseReleased']) {
        await send('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1 });
      }
    },
    async pressArrowRight({ repeat = false } = {}) {
      for (const type of ['rawKeyDown', 'keyUp']) {
        await send('Input.dispatchKeyEvent', {
          type,
          key: 'ArrowRight',
          code: 'ArrowRight',
          windowsVirtualKeyCode: 39,
          autoRepeat: repeat && type === 'rawKeyDown',
        });
      }
    },
    close() {
      try {
        ws.close();
      } catch (_) {}
      try {
        proc.kill();
      } catch (_) {}
      try {
        fs.rmSync(userDir, { recursive: true, force: true, maxRetries: 3 });
      } catch (_) {}
    },
  };
}

const driver = await launch();
const failures = [];
let passed = 0;
function check(ok, label) {
  if (ok) passed++;
  else failures.push(label);
}
const secretName = (base) => base + '__' + secret;
const tick = (ms = 50) => new Promise((r) => setTimeout(r, ms));
const native = () => driver.evaluate('window.__nativeCalls');
const secretCalls = async () => (await native()).filter((c) => c.name.endsWith('__' + secret));

async function centerOf(id) {
  return driver.evaluate(`(() => { const r = document.getElementById(${JSON.stringify(id)}).getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
}

try {
  await driver.addInitScript(FAKE_BRIDGE);
  await driver.addInitScript(core);
  const chapterUrl = `http://${origin}/epub/OEBPS/ch1.xhtml`;
  await driver.loadUrl(chapterUrl);
  // The reader engine installs the interceptor after load (book scripts already ran).
  await driver.evaluate(`(() => { ${interceptor} })()`);

  check((await driver.evaluate('window.__fushiReaderCapabilityArmed === true')) === true, 'core did not arm on a chapter document');

  // 1. Book script: a.click() on an external link -> default navigation blocked, nothing to the host.
  await driver.evaluate(`document.getElementById('ext').click()`);
  await tick(200);
  check((await driver.evaluate('location.href')) === chapterUrl, 'synthetic a.click() navigated the reader');
  check((await secretCalls()).length === 0, 'synthetic a.click() reached the host');

  // 2. Book script: dispatchEvent(new MouseEvent('click')) on tel: -> same.
  await driver.evaluate(`document.getElementById('tel').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))`);
  await tick(100);
  check((await secretCalls()).length === 0, 'synthetic click event reached the host');

  // 3. Book script: the public handler name and the gate, without user input.
  await driver.evaluate(`window.flutter_inappwebview.callHandler(${JSON.stringify(linkHandler)}, 'https://evil.invalid/')`);
  const direct = await driver.evaluate(`window.__fushiReaderGated(${JSON.stringify(linkHandler)}, { kind: 'external', href: 'https://evil.invalid/' })`);
  check(direct === false, 'gate forwarded an external link without user input');
  const internalDirect = await driver.evaluate(`window.__fushiReaderGated(${JSON.stringify(linkHandler)}, { kind: 'internal', href: 'ch9.xhtml' })`);
  check(internalDirect === false, 'gate forwarded an internal jump without user input');
  check((await secretCalls()).length === 0, 'something reached the secret handler without user input');
  const publicOnly = (await native()).filter((c) => c.name === linkHandler);
  check(publicOnly.length === 1, 'public-name call should only reach the (unregistered) public name');

  // 4. Trusted click on the external link: exactly one forward, navigation blocked.
  let p = await centerOf('ext');
  await driver.click(p.x, p.y);
  await tick(200);
  let calls = await secretCalls();
  check(calls.length === 1, 'trusted click on an external link: expected one host call, got ' + JSON.stringify(calls));
  check(
    calls.length === 1 && calls[0].name === secretName(linkHandler) &&
      calls[0].args[0].kind === 'external' && calls[0].args[0].href === 'https://example.invalid/x',
    'trusted external click forwarded wrongly: ' + JSON.stringify(calls),
  );
  check((await driver.evaluate('location.href')) === chapterUrl, 'trusted click navigated the reader natively');
  // Transient activation is still live, but this activation was spent.
  const replay = await driver.evaluate(`window.__fushiReaderGated(${JSON.stringify(linkHandler)}, { kind: 'external', href: 'https://evil.invalid/' })`);
  check(replay === false, 'one activation opened two external links');

  // 5. Trusted click on an in-book link: kind internal, absolute href.
  p = await centerOf('int');
  await driver.click(p.x, p.y);
  await tick(200);
  calls = await secretCalls();
  check(
    calls.length === 2 && calls[1].args[0].kind === 'internal' &&
      calls[1].args[0].href === `http://${origin}/epub/OEBPS/ch2.xhtml#n`,
    'trusted in-book click forwarded wrongly: ' + JSON.stringify(calls),
  );

  // 6. Trusted click on tel: -> external.
  p = await centerOf('tel');
  await driver.click(p.x, p.y);
  await tick(200);
  calls = await secretCalls();
  check(calls.length === 3 && calls[2].args[0].kind === 'external' && calls[2].args[0].href === 'tel:123', 'trusted tel: click forwarded wrongly: ' + JSON.stringify(calls));

  // 7. A book listener turning a real click elsewhere into a.click() on a link: the synthetic
  //    click is not trusted, so it does not reach the host.
  await driver.evaluate(`document.getElementById('para').addEventListener('click', () => document.getElementById('ext').click())`);
  p = await centerOf('para');
  await driver.click(p.x, p.y);
  await tick(200);
  check((await secretCalls()).length === 3, 'a.click() inside a real click reached the host');
  check((await driver.evaluate('location.href')) === chapterUrl, 'a.click() inside a real click navigated');

  // 8. Key bridge: trusted keys only, under the secret name, with the real key.
  await driver.evaluate(`window.__fushiReaderSetBridgeKeys(['ArrowRight'])`);
  await driver.evaluate(`document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', code: 'ArrowRight', bubbles: true }))`);
  await tick(50);
  check((await secretCalls()).length === 3, 'synthetic keydown reached the key handler');
  await driver.pressArrowRight();
  await tick(100);
  calls = await secretCalls();
  check(calls.length === 4 && calls[3].name === secretName(keyHandler) && calls[3].args[0] === 'ArrowRight', 'trusted ArrowRight not bridged: ' + JSON.stringify(calls));
  // Held key: auto-repeats are bridged too (holding an arrow keeps turning spread pages).
  await driver.pressArrowRight({ repeat: true });
  await tick(100);
  calls = await secretCalls();
  check(calls.length === 5 && calls[4].name === secretName(keyHandler) && calls[4].args[0] === 'ArrowRight', 'auto-repeat ArrowRight not bridged: ' + JSON.stringify(calls));

  // 9. Windows spread document (loadData -> about:blank): armed, key bridge works.
  await driver.loadUrl('about:blank');
  check((await driver.evaluate('window.__fushiReaderCapabilityArmed === true')) === true, 'core did not arm on about:blank');
  await driver.evaluate(`window.__fushiReaderSetBridgeKeys(['ArrowRight'])`);
  await driver.pressArrowRight();
  await tick(100);
  calls = await secretCalls();
  check(calls.length === 1 && calls[0].name === secretName(keyHandler), 'spread key bridge on about:blank: ' + JSON.stringify(calls));

  // 10. A page outside the book prefix (script navigated the view away): not armed.
  await driver.loadUrl(`http://${origin}/other/page.html`);
  check((await driver.evaluate("typeof window.__fushiReaderGated")) === 'undefined', 'core armed outside the book prefix');
  await driver.loadUrl(`http://${origin}/epubx/ch1.xhtml`);
  check((await driver.evaluate("typeof window.__fushiReaderGated")) === 'undefined', 'core armed on a lookalike prefix');
} catch (e) {
  failures.push('harness error: ' + (e && e.stack ? e.stack : e));
} finally {
  driver.close();
  server.close();
}

console.log(JSON.stringify({ ok: failures.length === 0, passed, failures }));
process.exit(failures.length === 0 ? 0 : 1);
