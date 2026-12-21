const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const source = fs.readFileSync(require.resolve('./content.js'), 'utf8');
function start() {
  const element = () => ({
    isConnected: true, style: {}, children: [],
    attachShadow() { return (this.shadow = element()); },
    append(...items) { this.children.push(...items); },
    appendChild(child) { this.children.push(child); child.parentNode = this; },
    prepend(child) { this.children.unshift(child); child.parentNode = this; },
    remove() { this.isConnected = false; },
    replaceWith() {}, querySelector() { return {}; }, focus() {}, setPointerCapture() {},
    addEventListener() {}, setAttribute() {},
  });
  const window = { addEventListener() {}, setAttribute() {}, removeEventListener() {} };
  window.top = window;
  const body = element();
  let calls = 0;
  const sandbox = {
    window, document: { body, createElement: element }, innerWidth: 500, innerHeight: 300,
    fushiLookupIsPageOrigin: () => true, fushiT: key => key, fushiCtxModalHost: null, fushiMarkSessionHost() {}, fushiCtxModalOnClose: null,
    fushiContainer: element(), fushiSetPopupShown() {}, fushiPendingLookupAnchor: {},
    requestAnimationFrame(cb) { cb(); }, fushiCancelHoverLeave() {},
    chrome: { runtime: { async sendMessage() { calls++; return { ok: true, dataUrl: 'full' }; } } },
    fushiCanvasOcrCropScreenshot: async (_, url, box) => {
      assert.equal(url, 'full');
      assert.equal(box.width, 40);
      assert.equal(box.height, 60);
      return { image: 'cropped' };
    },
  };
  vm.runInNewContext(source.slice(source.indexOf('(function installManualRegion()')), sandbox);
  window.fushiOfferRegion();
  return { window, body, calls: () => calls, button: sandbox.fushiContainer.children[0] };
}
test('ordinary page crop requires user drag and explicit confirmation, then expires', async () => {
  const { window, body, button, calls } = start();
  button.onclick({ isTrusted: false });
  assert.equal(body.children.length, 0);
  button.onclick({ isTrusted: true });
  const host = body.children[0];
  assert.equal(calls(), 0);
  const event = { isTrusted: true, isPrimary: true, target: host, button: 0 };
  host.onpointerdown({ ...event, clientX: 50, clientY: 80 });
  await host.onpointerup({ ...event, clientX: 10, clientY: 20 });
  assert.equal(calls(), 1);
  const attach = host.shadow.children[1].children[2];
  assert.equal(window.fushiConfirmedRegion(), null);
  attach.onclick({ isTrusted: false });
  assert.equal(window.fushiConfirmedRegion(), null);
  attach.onclick({ isTrusted: true });
  assert.equal(window.fushiConfirmedRegion(), 'cropped');
  window.fushiResetRegion();
  assert.equal(window.fushiConfirmedRegion(), null);
});
