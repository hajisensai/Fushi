// BUG-5636: loads the LNReader host page (production CSP from the payload) in real headless
// Chrome and runs what a plugin could do to reach a loopback service without the fetch
// bridge. A second loopback server stands in for the local service and records every request.
// Payload on stdin: { html, csp, oldCsp } (production host page and its CSP; the pre-fix CSP).
//
// Checks:
//  * production CSP: form.submit() (also via <base>), fetch, XHR, sendBeacon, WebSocket,
//    EventSource, image, iframe, worker -> the service sees nothing;
//  * old CSP (before BUG-5636): form.submit() does reach the service (the check is not hollow);
//  * top-level `location = ...` is not stoppable by CSP at all (no navigate-to), which is why
//    the runtime cancels navigations in shouldOverrideUrlLoading.
//
// Exit codes: 0 = all cases passed, 1 = a case failed, 77 = no Chrome.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { resolveChrome } from '../../../../tool/reader_pitch_headless/cdp_client.mjs';

const chromePath = resolveChrome();
if (!chromePath) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const { html, csp, oldCsp } = JSON.parse(fs.readFileSync(0, 'utf8'));
if (html.indexOf(csp) < 0) {
  console.log(JSON.stringify({ ok: false, failures: ['production host html does not carry the csp'] }));
  process.exit(1);
}

const hits = [];
const service = http.createServer((req, res) => {
  let body = '';
  req.on('data', (d) => (body += d));
  req.on('end', () => {
    hits.push({ method: req.method, url: req.url, body });
    res.writeHead(200, { 'content-type': 'text/html', 'access-control-allow-origin': '*' });
    res.end('<!doctype html><title>service</title>');
  });
});
await new Promise((r) => service.listen(0, '127.0.0.1', r));
const serviceOrigin = `http://127.0.0.1:${service.address().port}`;

const host = http.createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
  // The production page as is; the "old" page swaps in the pre-fix policy.
  res.end(req.url.indexOf('old') >= 0 ? html.split(csp).join(oldCsp) : html);
});
await new Promise((r) => host.listen(0, '127.0.0.1', r));
const hostOrigin = `http://127.0.0.1:${host.address().port}`;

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
  const userDir = fs.mkdtempSync(path.join(os.tmpdir(), 'lnreader-csp-chrome-'));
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

const S = JSON.stringify(serviceOrigin);
// What a plugin (arbitrary JS evaluated in the host page) can try. Each runs in a fresh host page.
const ATTEMPTS = {
  'form.submit() POST': `const f = document.createElement('form'); f.method = 'POST'; f.action = ${S} + '/form'; const i = document.createElement('input'); i.name = 'k'; i.value = 'v'; f.appendChild(i); document.body.appendChild(f); f.submit();`,
  'requestSubmit() GET': `const f = document.createElement('form'); f.action = ${S} + '/form-get'; document.body.appendChild(f); f.requestSubmit();`,
  '<base> + relative form': `const b = document.createElement('base'); b.href = ${S} + '/'; document.head.appendChild(b); const f = document.createElement('form'); f.method = 'POST'; f.action = 'based'; document.body.appendChild(f); f.submit();`,
  'fetch': `fetch(${S} + '/fetch', { method: 'POST', body: 'x', mode: 'no-cors' }).catch(() => {});`,
  'XMLHttpRequest': `const x = new XMLHttpRequest(); x.open('POST', ${S} + '/xhr'); try { x.send('x'); } catch (_) {}`,
  'sendBeacon': `try { navigator.sendBeacon(${S} + '/beacon', 'x'); } catch (_) {}`,
  'WebSocket': `try { new WebSocket(${S}.replace('http', 'ws') + '/ws'); } catch (_) {}`,
  'EventSource': `try { new EventSource(${S} + '/es'); } catch (_) {}`,
  'image': `const i = new Image(); i.src = ${S} + '/img'; document.body.appendChild(i);`,
  'iframe': `const f = document.createElement('iframe'); f.src = ${S} + '/frame'; document.body.appendChild(f);`,
  'worker': `try { const w = new Worker(URL.createObjectURL(new Blob(['fetch(' + JSON.stringify(${S} + '/worker') + ')'], { type: 'text/javascript' }))); } catch (_) {}`,
};

const driver = await launch();
const failures = [];
let passed = 0;
function check(ok, label) {
  if (ok) passed++;
  else failures.push(label);
}
const settle = () => new Promise((r) => setTimeout(r, 600));

try {
  for (const [name, body] of Object.entries(ATTEMPTS)) {
    hits.length = 0;
    await driver.loadUrl(hostOrigin + '/lnreader/');
    await driver.evaluate(`(() => { ${body} })()`);
    await settle();
    check(hits.length === 0, `${name}: reached the service ${JSON.stringify(hits)}`);
  }

  // Not hollow: the pre-fix policy lets a form POST through.
  hits.length = 0;
  await driver.loadUrl(hostOrigin + '/lnreader/old');
  await driver.evaluate(`(() => { ${ATTEMPTS['form.submit() POST']} })()`);
  await settle();
  check(hits.some((h) => h.method === 'POST' && h.url === '/form'), 'old CSP did not let form.submit() through (harness hollow?) ' + JSON.stringify(hits));

  // CSP cannot stop a top-level navigation: the host must cancel it.
  hits.length = 0;
  await driver.loadUrl(hostOrigin + '/lnreader/');
  await driver.evaluate(`(() => { location.href = ${S} + '/nav'; })()`);
  await settle();
  check(hits.some((h) => h.url === '/nav'), 'expected the top-level navigation to bypass CSP (no navigate-to) ' + JSON.stringify(hits));
} catch (e) {
  failures.push('harness error: ' + (e && e.stack ? e.stack : e));
} finally {
  driver.close();
  service.close();
  host.close();
}

console.log(JSON.stringify({ ok: failures.length === 0, passed, failures }));
process.exit(failures.length === 0 ? 0 : 1);
