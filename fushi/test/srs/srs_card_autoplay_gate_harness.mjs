// BUG-3546 follow-up: runs the production SRS card shell (srsCardShellHtml with the
// autoplay gate) in real headless Chrome started with
// --autoplay-policy=no-user-gesture-required — the policy the Windows card face
// (WebView2) effectively has — and checks that every way a card page can make a
// media element play is refused while the deck has autoplay off, that user
// clicks / keys still play, and that nothing is refused while autoplay is on.
// Also: the next card stops every page medium still sounding (N-JACNGS-K) and
// the shell's key bridge beats card-script keydown listeners (OO3O-3ljda).
// Payload is produced by srs_card_autoplay_gate_test.dart.
//
// Exit codes: 0 = all cases passed, 1 = a case failed, 77 = no Chrome.
import fs from 'node:fs';
import http from 'node:http';
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';

if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const payload = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));

// 2 s, 440 Hz, mono 8 kHz 16-bit PCM WAV as a data: URL (no network, no files).
function toneWav() {
  const rate = 8000;
  const n = rate * 2;
  const buf = Buffer.alloc(44 + n * 2);
  buf.write('RIFF', 0);
  buf.writeUInt32LE(36 + n * 2, 4);
  buf.write('WAVE', 8);
  buf.write('fmt ', 12);
  buf.writeUInt32LE(16, 16);
  buf.writeUInt16LE(1, 20);
  buf.writeUInt16LE(1, 22);
  buf.writeUInt32LE(rate, 24);
  buf.writeUInt32LE(rate * 2, 28);
  buf.writeUInt16LE(2, 32);
  buf.writeUInt16LE(16, 34);
  buf.write('data', 36);
  buf.writeUInt32LE(n * 2, 40);
  for (let i = 0; i < n; i++) {
    buf.writeInt16LE(Math.round(8000 * Math.sin((i * 2 * Math.PI * 440) / rate)), 44 + i * 2);
  }
  return 'data:audio/wav;base64,' + buf.toString('base64');
}
const SRC = toneWav();

// Every way a card page can start playback by itself. Each body returns the
// media element it started; the harness then waits and reads `paused`.
const PAGE_PATHS = {
  'play() from a canplay-style callback': `const a = new Audio(SRC); host.appendChild(a); a.play().catch(() => {}); return a;`,
  'inserted with the autoplay attribute': `const a = document.createElement('audio'); a.src = SRC; a.autoplay = true; host.appendChild(a); return a;`,
  'el.autoplay = true after insertion': `const a = document.createElement('audio'); a.src = SRC; host.appendChild(a); await tick(); a.autoplay = true; return a;`,
  "setAttribute('autoplay') after insertion": `const a = document.createElement('audio'); a.src = SRC; host.appendChild(a); await tick(); a.setAttribute('autoplay', ''); return a;`,
  "toggleAttribute('autoplay') after insertion": `const a = document.createElement('audio'); a.src = SRC; host.appendChild(a); await tick(); a.toggleAttribute('autoplay'); return a;`,
  'detached new Audio() with autoplay = true': `const a = new Audio(); a.autoplay = true; a.src = SRC; window.__keep = a; return a;`,
  "detached element with setAttribute('autoplay')": `const a = document.createElement('audio'); a.setAttribute('autoplay', ''); a.src = SRC; window.__keep = a; return a;`,
  'autoplay media inside a shadow root': `const h = document.createElement('div'); host.appendChild(h); const s = h.attachShadow({ mode: 'closed' }); s.innerHTML = '<audio autoplay src="' + SRC + '"></audio>'; return s.firstChild;`,
  'play() through another realm (iframe) prototype': `const f = document.createElement('iframe'); host.appendChild(f); const p = f.contentWindow.HTMLMediaElement.prototype.play; const a = new Audio(SRC); host.appendChild(a); try { p.call(a).catch(() => {}); } catch (_) {} return a;`,
  // Native controls are only trusted together with a live user activation.
  'another-realm play() on <audio controls> without a user gesture': `const f = document.createElement('iframe'); host.appendChild(f); const p = f.contentWindow.HTMLMediaElement.prototype.play; const a = new Audio(SRC); a.controls = true; host.appendChild(a); try { p.call(a).catch(() => {}); } catch (_) {} return a;`,
  'setAttribute through another realm (iframe) prototype': `const f = document.createElement('iframe'); host.appendChild(f); const set = f.contentWindow.Element.prototype.setAttribute; const a = document.createElement('audio'); a.src = SRC; host.appendChild(a); await tick(); set.call(a, 'autoplay', ''); return a;`,
};

const PRELUDE = `
  const SRC = ${JSON.stringify(SRC)};
  const tick = () => new Promise((r) => setTimeout(r, 0));
  const settle = () => new Promise((r) => setTimeout(r, 700));
  const host = document.createElement('div');
  host.style.cssText = 'position:fixed;left:0;top:0;width:400px;height:200px;z-index:9';
  document.body.appendChild(host);
`;

// The policy the Windows card face (WebView2) effectively has.
const driver = await launchChromeDriver({ args: ['--autoplay-policy=no-user-gesture-required'] });
// The shell is served from a real http origin, as the card face is (https://srs.local/media/):
// a frame the page adds is same-origin with it, so the other-realm paths below are reachable.
// Every navigation to it loads a fresh document.
const server = http.createServer((req, res) => {
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
  res.end(payload.shell);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const shellUrl = `http://127.0.0.1:${server.address().port}/media/`;
const failures = [];
let passed = 0;
function check(ok, label) {
  if (ok) passed++;
  else failures.push(label);
}

async function runPagePath(name, body, autoplayOn) {
  await driver.navigate(shellUrl);
  return driver.evalHere(`(async () => {
    ${autoplayOn ? payload.on : payload.off}
    ${PRELUDE}
    const el = await (async () => { ${body} })();
    await settle();
    return { paused: el.paused, time: el.currentTime };
  })()`);
}

try {
  for (const [name, body] of Object.entries(PAGE_PATHS)) {
    // Autoplay on: the same path really plays here (proves the Chrome policy
    // lets page media play without a gesture, so the "off" case is not hollow).
    const on = await runPagePath(name, body, true);
    check(on.paused === false, `on: ${name} should play, got ${JSON.stringify(on)}`);
    const off = await runPagePath(name, body, false);
    check(off.paused === true && off.time === 0, `off: ${name} must stay silent, got ${JSON.stringify(off)}`);
  }

  // Autoplay off: a user click whose handler calls play() plays; a timer
  // play() after that click does not.
  await driver.navigate(shellUrl);
  await driver.evalHere(`(async () => {
    ${payload.off}
    ${PRELUDE}
    const a = new Audio(SRC); host.appendChild(a); window.__a = a;
    const b = document.createElement('button'); b.textContent = 'play';
    b.style.cssText = 'position:absolute;left:0;top:0;width:120px;height:40px';
    b.onclick = () => { a.play().catch(() => {}); };
    host.appendChild(b); b.focus();
    window.__b = b;
    return true;
  })()`);
  await driver.click(40, 20);
  const clicked = await driver.evalHere(`(async () => { await new Promise((r) => setTimeout(r, 700)); return { paused: __a.paused }; })()`);
  check(clicked.paused === false, `off: user click -> play() must play, got ${JSON.stringify(clicked)}`);
  const later = await driver.evalHere(`(async () => {
    const a2 = new Audio(${JSON.stringify(SRC)}); document.body.appendChild(a2);
    let refused = null;
    await a2.play().then(() => { refused = false; }, (e) => { refused = e.name; });
    return { refused, paused: a2.paused };
  })()`);
  check(later.refused === 'NotAllowedError' && later.paused === true, `off: play() after the click dispatch is refused, got ${JSON.stringify(later)}`);

  // Autoplay off: a key press handled by the card's own script (keyboard
  // user) plays. Not Enter / Space: the shell's key bridge owns those (they
  // flip / rate the card and never reach the page).
  await driver.navigate(shellUrl);
  await driver.evalHere(`(async () => {
    ${payload.off}
    ${PRELUDE}
    const a = new Audio(SRC); host.appendChild(a); window.__a = a;
    const b = document.createElement('button'); b.textContent = 'play';
    b.onkeydown = (e) => { if (e.key === 'a') a.play().catch(() => {}); };
    host.appendChild(b); b.focus();
    return document.activeElement === b;
  })()`);
  await driver.pressKey({ key: 'a', code: 'KeyA', keyCode: 65, text: 'a' });
  const keyed = await driver.evalHere(`(async () => { await new Promise((r) => setTimeout(r, 700)); return { paused: __a.paused }; })()`);
  check(keyed.paused === false, `off: key press -> play() must play, got ${JSON.stringify(keyed)}`);

  // Autoplay off: the native play button of <audio controls> (no page play()
  // call; the play event arrives after the gesture flag is reset).
  await driver.navigate(shellUrl);
  const box = await driver.evalHere(`(async () => {
    ${payload.off}
    ${PRELUDE}
    const a = document.createElement('audio'); a.controls = true; a.src = SRC;
    a.style.cssText = 'position:absolute;left:0;top:0;width:300px;height:54px';
    host.appendChild(a); window.__a = a;
    await new Promise((r) => { if (a.readyState >= 1) r(); else a.addEventListener('loadedmetadata', r, { once: true }); });
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    const rect = a.getBoundingClientRect();
    return { x: rect.left, y: rect.top, h: rect.height };
  })()`);
  await driver.click(box.x + 22, box.y + box.h / 2);
  const native = await driver.evalHere(`(async () => { await new Promise((r) => setTimeout(r, 700)); return { paused: __a.paused }; })()`);
  check(native.paused === false, `off: native controls play button must play, got ${JSON.stringify(native)}`);

  // N-JACNGS-K: the next card (or the flip) stops every page medium still
  // sounding — also ones the content swap cannot reach (a detached
  // new Audio(), a shadow root), not only <audio> under the card root.
  await driver.navigate(shellUrl);
  const swapped = await driver.evalHere(`(async () => {
    ${payload.on}
    ${PRELUDE}
    const inDoc = new Audio(SRC); document.getElementById('fushi-card-root').appendChild(inDoc);
    const detached = new Audio(SRC); window.__keep = detached;
    const h = document.createElement('div'); document.getElementById('fushi-card-root').appendChild(h);
    const s = h.attachShadow({ mode: 'closed' }); s.innerHTML = '<audio src="' + SRC + '"></audio>';
    const shadowed = s.firstChild;
    for (const m of [inDoc, detached, shadowed]) m.play().catch(() => {});
    await settle();
    const before = [inDoc, detached, shadowed].map((m) => m.paused);
    ${payload.next}
    await settle();
    return { before, after: [inDoc, detached, shadowed].map((m) => m.paused) };
  })()`);
  check(
    JSON.stringify(swapped.before) === '[false,false,false]' &&
      JSON.stringify(swapped.after) === '[true,true,true]',
    `next card must stop all page media, got ${JSON.stringify(swapped)}`,
  );

  // OO3O-3ljda + BUG-5638: the key bridge lives in the capability gate's document-start
  // closure (initialUserScripts), so it runs before the shell and every card script; it
  // hands Space back to the host under the secret handler name even when the card template's
  // own script hooks keydown on window capture and stops propagation. The gate is built for
  // the shell URL (it does not arm elsewhere).
  {
    await driver.addInitScript(
      "window.__calls = []; window.flutter_inappwebview = { callHandler: function(n, a) { window.__calls.push([n, a]); return Promise.resolve(null); } };\n" +
        payload.core.split('"__DOC__"').join(JSON.stringify(shellUrl)),
    );
    await driver.navigate(shellUrl);
    const armed = await driver.evalHere(`(async () => {
      ${payload.on}
      window.addEventListener('keydown', (e) => { e.stopImmediatePropagation(); e.stopPropagation(); }, true);
      document.addEventListener('keydown', (e) => { e.stopPropagation(); }, true);
      // A card script calling the public names directly: they are not registered in Dart.
      window.flutter_inappwebview.callHandler('onSrsReviewKey', 'Space');
      return {
        armed: window.__fushiSrsCapabilityArmed === true,
        noGesture: window.__fushiSrsGated('onSrsCardLink', { kind: 'external', href: 'https://example.invalid/' }),
        secretInHtml: document.documentElement.outerHTML.indexOf(${JSON.stringify(payload.secret)}) >= 0,
        scripts: Array.prototype.some.call(document.scripts, (s) => s.textContent.indexOf(${JSON.stringify(payload.secret)}) >= 0),
      };
    })()`);
    check(armed.armed === true, `capability gate must arm on the shell URL, got ${JSON.stringify(armed)}`);
    check(armed.noGesture === false, 'gate must refuse an external open without a user gesture');
    check(armed.secretInHtml === false && armed.scripts === false, 'secret must not be in the DOM');
    await driver.pressKey({ key: ' ', code: 'Space', keyCode: 32, text: ' ' });
    const bridged = await driver.evalHere(`(async () => { await new Promise((r) => setTimeout(r, 100)); return window.__calls; })()`);
    check(
      bridged.some((c) => c[0] === 'onSrsReviewKey__' + payload.secret && c[1] === 'Space'),
      `Space must reach the host bridge (secret name) despite card script listeners, got ${JSON.stringify(bridged)}`,
    );
    // A real click grants exactly one external open (Chrome's own user activation).
    await driver.click(5, 5);
    const opened = await driver.evalHere(`(async () => [
      window.__fushiSrsGated('onSrsCardLink', { kind: 'external', href: 'https://example.invalid/a' }),
      window.__fushiSrsGated('onSrsCardLink', { kind: 'external', href: 'https://example.invalid/b' }),
    ])()`);
    check(
      JSON.stringify(opened) === '[true,false]',
      `one trusted click must allow exactly one external open, got ${JSON.stringify(opened)}`,
    );
    const calls = await driver.evalHere('window.__calls');
    check(
      calls.filter((c) => c[0] === 'onSrsCardLink__' + payload.secret).length === 1,
      `exactly one external open must reach the host, got ${JSON.stringify(calls)}`,
    );
  }
} finally {
  driver.close();
  server.close();
}

if (failures.length) {
  for (const f of failures) console.log('FAIL ' + f);
  process.exitCode = 1;
} else {
  console.log('PASS ' + passed + ' browser checks');
}
