// BUG-6140: runs the production reader capability core (document-start script), the production
// body event bridge (`fushiBridge`, gated events routed to the gate) and the production link
// interceptor module (assets/reader_engine/link_interceptor.js) in real headless Chrome, and drives
// them with trusted CDP input and with the things an EPUB script can do on its own.
// Payload on stdin (see reader_bridge_capability_test.dart):
//   { core, bridge, interceptor, secret, gated: [names], engineEvent }
// `__ORIGIN__` in core is replaced with the loopback origin this harness serves.
//
// Exit codes: 0 = all cases passed, 1 = a case failed, 77 = no Chrome.
import fs from 'node:fs';
import http from 'node:http';
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';

if (!resolveChrome()) {
  console.log('Chrome unavailable');
  process.exit(77);
}
const payload = JSON.parse(fs.readFileSync(0, 'utf8'));
const { secret, gated, engineEvent } = payload;

const CHAPTER = `<!doctype html><html><head><meta charset="utf-8"></head><body style="margin:0;height:2000px">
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
      return Promise.resolve('ack:' + String(name));
    }
  };
})();`;

const driver = await launchChromeDriver();
const failures = [];
let passed = 0;
function check(ok, label) {
  if (ok) passed++;
  else failures.push(label);
}
const secretName = (base) => base + '__' + secret;
const tick = (ms = 50) => new Promise((r) => setTimeout(r, ms));
const native = () => driver.evalHere('window.__nativeCalls');
const secretCalls = async () => (await native()).filter((c) => c.name.endsWith('__' + secret));
const ENVELOPE = { doc: 1, gen: 0 };
const isEnvelope = (v) => v && v.doc === ENVELOPE.doc && v.gen === ENVELOPE.gen;

async function centerOf(id) {
  return driver.evalHere(`(() => { const r = document.getElementById(${JSON.stringify(id)}).getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
}

// What the reader does after load: install the event bridge and the engine (the link
// interceptor module runs inside the engine as function(C, K)). Book scripts already ran.
async function installEngine() {
  await driver.evalHere(`(() => { ${payload.bridge} })()`);
  await driver.evalHere(`(function(C, K) { ${payload.interceptor} })({}, {})`);
}

try {
  check(gated.includes('onInternalLink') && gated.includes('onSwipe') && gated.includes('onSpreadKey'),
    'registry gates missing: ' + JSON.stringify(gated));
  check(!gated.includes(engineEvent), 'engine event is gated: ' + engineEvent);

  await driver.addInitScript(FAKE_BRIDGE);
  await driver.addInitScript(core);
  const chapterUrl = `http://${origin}/epub/OEBPS/ch1.xhtml`;
  await driver.navigate(chapterUrl);
  await installEngine();

  check((await driver.evalHere('window.__fushiReaderCapabilityArmed === true')) === true, 'core did not arm on a chapter document');

  // 1. Book script: a.click() on an external link -> default navigation blocked, nothing to the host.
  await driver.evalHere(`document.getElementById('ext').click()`);
  await tick(200);
  check((await driver.evalHere('location.href')) === chapterUrl, 'synthetic a.click() navigated the reader');
  check((await native()).length === 0, 'synthetic a.click() reached the host: ' + JSON.stringify(await native()));

  // 2. Book script: dispatchEvent(new MouseEvent('click')) on tel: -> same.
  await driver.evalHere(`document.getElementById('tel').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }))`);
  await tick(100);
  check((await native()).length === 0, 'synthetic click event reached the host');

  // 3. Book script without user input: the bridge, the gate and the public names.
  await driver.evalHere(`window.fushiBridge.emit('onInternalLink', 'https://evil.invalid/')`);
  await driver.evalHere(`window.fushiBridge.emit('onSwipe', 'left')`);
  await driver.evalHere(`window.fushiBridge.emit('onSpreadKey', 'Ctrl+KeyQ')`);
  const direct = await driver.evalHere(`window.__fushiReaderGated('onInternalLink', ['https://evil.invalid/', ${JSON.stringify(ENVELOPE)}])`);
  check(direct === false, 'gate forwarded a link without user activation');
  const swipeDirect = await driver.evalHere(`window.__fushiReaderGated('onSwipe', ['left', ${JSON.stringify(ENVELOPE)}])`);
  check(swipeDirect === false, 'gate forwarded a swipe without user input');
  await driver.evalHere(`window.flutter_inappwebview.callHandler('onInternalLink', 'https://evil.invalid/')`);
  check((await secretCalls()).length === 0, 'something reached a secret handler without user input');
  const publicLinks = (await native()).filter((c) => c.name === 'onInternalLink');
  check(publicLinks.length === 1, 'only the direct public-name call should reach the (unregistered) public name: ' + JSON.stringify(publicLinks));
  // Gate tampering: the entry points are non-writable / non-configurable.
  const tamper = await driver.evalHere(`(() => { try { window.__fushiReaderGated = function(){ return true; }; } catch (e) {} try { Object.defineProperty(window, '__fushiReaderGated', { value: 1 }); } catch (e) { return 'locked'; } return 'open'; })()`);
  check(tamper === 'locked', 'gate entry could be redefined');

  // 4. Engine-class events keep their public name (no gate) and carry the envelope.
  await driver.evalHere(`window.fushiBridge.emit(${JSON.stringify(engineEvent)})`);
  const engineCalls = (await native()).filter((c) => c.name === engineEvent);
  check(engineCalls.length === 1 && isEnvelope(engineCalls[0].args[0]), 'engine event not sent on its public name: ' + JSON.stringify(engineCalls));

  // 5. Trusted click on the external link: exactly one forward with the envelope, navigation blocked.
  let p = await centerOf('ext');
  await driver.click(p.x, p.y);
  await tick(200);
  let calls = await secretCalls();
  check(calls.length === 1, 'trusted click on an external link: expected one host call, got ' + JSON.stringify(calls));
  check(
    calls.length === 1 && calls[0].name === secretName('onInternalLink') &&
      Array.isArray(calls[0].args[0]) && calls[0].args[0][0] === 'https://example.invalid/x' &&
      isEnvelope(calls[0].args[0][1]),
    'trusted external click forwarded wrongly: ' + JSON.stringify(calls),
  );
  check((await driver.evalHere('location.href')) === chapterUrl, 'trusted click navigated the reader natively');
  // Transient activation is still live, but this activation was spent.
  const replay = await driver.evalHere(`window.__fushiReaderGated('onInternalLink', ['https://evil.invalid/', ${JSON.stringify(ENVELOPE)}])`);
  check(replay === false, 'one activation opened two links');

  // 6. Trusted click on an in-book link: absolute href.
  p = await centerOf('int');
  await driver.click(p.x, p.y);
  await tick(200);
  calls = await secretCalls();
  check(
    calls.length === 2 && calls[1].args[0][0] === `http://${origin}/epub/OEBPS/ch2.xhtml#n`,
    'trusted in-book click forwarded wrongly: ' + JSON.stringify(calls),
  );

  // 7. A book listener turning a real click elsewhere into a.click() on a link: the synthetic
  //    click is not trusted, so it does not reach the host.
  await driver.evalHere(`document.getElementById('para').addEventListener('click', () => document.getElementById('ext').click())`);
  p = await centerOf('para');
  await driver.click(p.x, p.y);
  await tick(200);
  check((await secretCalls()).length === 2, 'a.click() inside a real click reached the host');
  check((await driver.evalHere('location.href')) === chapterUrl, 'a.click() inside a real click navigated');

  // 8. Input-class events go through the gate right after real input, with the bridge's
  //    receipt (the mouse-hold back-pressure waits on it), and not after the input went stale.
  const receipt = await driver.evalHere(`window.fushiBridge.emit('onSwipe', 'left')`);
  calls = await secretCalls();
  check(
    calls.length === 3 && calls[2].name === secretName('onSwipe') &&
      calls[2].args[0][0] === 'left' && isEnvelope(calls[2].args[0][1]),
    'swipe after real input not forwarded: ' + JSON.stringify(calls),
  );
  check(receipt === 'ack:' + secretName('onSwipe'), 'emit did not resolve to the host receipt: ' + JSON.stringify(receipt));
  await tick(1300);
  const staleReceipt = await driver.evalHere(`window.fushiBridge.emit('onSwipe', 'right')`);
  check((await secretCalls()).length === 3, 'swipe forwarded with stale input');
  check(staleReceipt === null, 'refused gated emit should resolve to null: ' + JSON.stringify(staleReceipt));

  // 9. A trusted wheel tick counts as input (wheel paging / boundary swipes).
  // CDP can acknowledge dispatch before the page sees the wheel. Arm first,
  // then emit at delivery so a busy runner cannot consume the input window.
  await driver.evalHere(`(() => {
    window.__testWheelResult = new Promise((resolve) => {
      const timeout = setTimeout(() => {
        window.removeEventListener('wheel', onWheel, true);
        resolve(false);
      }, 5000);
      function onWheel(event) {
        if (!event.isTrusted || event.deltaY <= 0) return;
        window.removeEventListener('wheel', onWheel, true);
        clearTimeout(timeout);
        resolve(true);
      }
      window.addEventListener('wheel', onWheel, { capture: true, passive: true });
    }).then(async (received) => {
      if (!received) return false;
      await window.fushiBridge.emit('onWheelPaginate', 'forward', 'vertical', 'mouse');
      return true;
    });
  })()`);
  await driver.send('Input.dispatchMouseEvent', { type: 'mouseWheel', x: 100, y: 300, deltaX: 0, deltaY: 120 });
  check(await driver.evalHere('window.__testWheelResult'), 'Chrome did not deliver a trusted wheel event');
  calls = await secretCalls();
  check(calls.length === 4 && calls[3].name === secretName('onWheelPaginate'), 'wheel paging after a real wheel tick not forwarded: ' + JSON.stringify(calls));

  // 10. Windows spread document (loadData -> about:blank): armed.
  await driver.navigate('about:blank');
  check((await driver.evalHere('window.__fushiReaderCapabilityArmed === true')) === true, 'core did not arm on about:blank');

  // 11. A page outside the book prefix (script navigated the view away): not armed, so gated
  //     events fall back to the public (unregistered) name.
  await driver.navigate(`http://${origin}/other/page.html`);
  check((await driver.evalHere("typeof window.__fushiReaderGated")) === 'undefined', 'core armed outside the book prefix');
  await installEngine();
  const before = (await secretCalls()).length;
  p = await centerOf('ext');
  await driver.click(p.x, p.y);
  await tick(200);
  check((await secretCalls()).length === before, 'a page outside the book reached a secret handler');
  await driver.navigate(`http://${origin}/epubx/ch1.xhtml`);
  check((await driver.evalHere("typeof window.__fushiReaderGated")) === 'undefined', 'core armed on a lookalike prefix');
} catch (e) {
  failures.push('harness error: ' + (e?.stack ?? e));
} finally {
  driver.close();
  server.close();
}

console.log(JSON.stringify({ ok: failures.length === 0, passed, failures }));
process.exit(failures.length === 0 ? 0 : 1);
