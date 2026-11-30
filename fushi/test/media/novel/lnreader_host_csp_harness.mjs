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
import fs from 'node:fs';
import http from 'node:http';
import { launchChromeDriver, resolveChrome } from '../../../../tool/reader_pitch_headless/cdp_client.mjs';

if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const { html, csp, oldCsp } = JSON.parse(fs.readFileSync(0, 'utf8'));
if (!html.includes(csp)) {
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
  res.end(req.url.includes('old') ? html.split(csp).join(oldCsp) : html);
});
await new Promise((r) => host.listen(0, '127.0.0.1', r));
const hostOrigin = `http://127.0.0.1:${host.address().port}`;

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

const driver = await launchChromeDriver();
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
    await driver.navigate(hostOrigin + '/lnreader/');
    await driver.evalHere(`(() => { ${body} })()`);
    await settle();
    check(hits.length === 0, `${name}: reached the service ${JSON.stringify(hits)}`);
  }

  // Not hollow: the pre-fix policy lets a form POST through.
  hits.length = 0;
  await driver.navigate(hostOrigin + '/lnreader/old');
  await driver.evalHere(`(() => { ${ATTEMPTS['form.submit() POST']} })()`);
  await settle();
  check(hits.some((h) => h.method === 'POST' && h.url === '/form'), 'old CSP did not let form.submit() through (harness hollow?) ' + JSON.stringify(hits));

  // CSP cannot stop a top-level navigation: the host must cancel it.
  hits.length = 0;
  await driver.navigate(hostOrigin + '/lnreader/');
  await driver.evalHere(`(() => { location.href = ${S} + '/nav'; })()`);
  await settle();
  check(hits.some((h) => h.url === '/nav'), 'expected the top-level navigation to bypass CSP (no navigate-to) ' + JSON.stringify(hits));
} catch (e) {
  failures.push('harness error: ' + (e?.stack ?? e));
} finally {
  driver.close();
  service.close();
  host.close();
}

console.log(JSON.stringify({ ok: failures.length === 0, passed, failures }));
process.exit(failures.length === 0 ? 0 : 1);
