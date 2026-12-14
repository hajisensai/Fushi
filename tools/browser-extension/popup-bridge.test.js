const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const routes = require('./scripts/popup-bridge-fixture.js')();

const read = file => fs.readFileSync(path.resolve(__dirname, file), 'utf8');
const source = read('../../fushi/lib/src/lookup/popup_bridge_manifest.dart');
const hosts = {
  shim: read('bridge-shim.js'),
  side: read('side-panel.js'),
  nested: read('nested-popup-host.js'),
  popup: read('vendor/popup.js'),
  sources: [
    read('vendor/selection.js'), read('vendor/dict-media.js'),
    read('../../fushi/assets/popup/dict-media.js'), read('../../fushi/assets/popup/global_lookup_host.js'),
  ],
};

test('manifest loads before any extension bridge and in the side panel resource set', () => {
  const manifest = JSON.parse(read('manifest.json'));
  const order = (scripts, entry) => {
    const i = scripts.indexOf('popup-bridge.generated.js');
    assert.ok(i >= 0 && i < scripts.indexOf(entry), entry);
  };
  order(manifest.content_scripts.find(s => s.js.includes('bridge-shim.js')).js, 'bridge-shim.js');
  order([...read('side-panel.html').matchAll(/<script src="([^"]+)"/g)].map(m => m[1]), 'side-panel.js');
  assert.ok(manifest.web_accessible_resources.some(s =>
    s.resources.includes('side-panel.js') && s.resources.includes('popup-bridge.generated.js')));
});

test('only explicit nested relays can cross the parent boundary', () => {
  const forward = Object.keys(routes.forward);
  assert.ok(Object.isFrozen(routes.forward));
  for (const name of forward) {
    assert.equal(routes.content[name], true);
    assert.equal(routes.nested[name], true);
  }
  for (const name of ['openLink', 'srsOpenCard', 'mineEntry', 'duplicateCheck', 'favoriteCheck']) {
    assert.equal(routes.forward[name], true);
  }
  for (const name of ['onLinkClick', 'tapOutside', 'popupRendered', 'openSentenceContextModal']) {
    assert.equal(routes.nested[name], true);
    assert.notEqual(routes.forward[name], true);
  }
  for (const name of ['getDictAsset', 'playWordAudioNative', '_fushiLockBridge', 'unknown', '__proto__']) {
    assert.notEqual(routes.forward[name], true);
    assert.notEqual(routes.nested[name], true);
  }
});

test('source projection is current and handler drift breaks verification', async () => {
  const { readBridges, verifyBridges, buildExtensionManifest } = await import('./scripts/popup-bridge.mjs');
  const entries = readBridges(source);
  verifyBridges(entries, hosts);
  assert.equal(buildExtensionManifest(entries), read('popup-bridge.generated.js').replace(/\r\n/g, '\n'));
  assert.throws(() => verifyBridges(entries, {
    ...hosts, popup: hosts.popup + "\nbridge.callHandler('unexpectedHandler');",
  }), /unexpectedHandler/);
  assert.throws(() => verifyBridges(entries, {
    ...hosts, side: hosts.side.replace("name === 'favoriteEntry'", "name === 'unknown'"),
  }), /unknown/);
  assert.throws(() => verifyBridges(entries, {
    ...hosts, shim: hosts.shim.replace("case 'openInAnki':", ''),
  }), /openInAnki/);
  assert.throws(() => readBridges(source.replace("'mineEntry'", "'duplicateCheck'")), /bridge name/);
});

test('every popup-realm bridge call goes through the capability gate', async () => {
  const { readBridges, verifyBridges, ungatedCalls } = await import('./scripts/popup-bridge.mjs');
  const entries = readBridges(source);
  assert.deepEqual(ungatedCalls(hosts.popup, { gate: true }), []);
  for (const text of hosts.sources) assert.deepEqual(ungatedCalls(text), []);
  // 旁路：脚本直接调平台桥，宿主声明 false 也会被发出去。
  assert.throws(() => verifyBridges(entries, {
    ...hosts, sources: [...hosts.sources, "window.flutter_inappwebview.callHandler('getDictAsset', {});"],
  }), /bypasses __fushiPopupBridge/);
  assert.throws(() => verifyBridges(entries, {
    ...hosts, sources: [...hosts.sources, "const b = window.flutter_inappwebview;\nb.callHandler('reportJsError', {});"],
  }), /b\.callHandler\('reportJsError'/);
  // 闸门只能有一处直接转发；握手只认 popup.js。
  assert.throws(() => verifyBridges(entries, {
    ...hosts, popup: hosts.popup + '\nwindow.flutter_inappwebview.callHandler(name);',
  }), /gate forwards 2 times/);
  assert.throws(() => verifyBridges(entries, {
    ...hosts, sources: [...hosts.sources, "bridge.callHandler('_fushiLockBridge');"],
  }), /_fushiLockBridge/);
  assert.deepEqual(ungatedCalls("bridge.callHandler('_fushiLockBridge');"), ["bridge.callHandler('_fushiLockBridge'"]);
  // 整行注释里的写法不算调用。
  assert.deepEqual(ungatedCalls("// window.flutter_inappwebview.callHandler('textSelected')"), []);
});
