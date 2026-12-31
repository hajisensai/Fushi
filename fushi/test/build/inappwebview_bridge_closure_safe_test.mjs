// Behaviour harness for inappwebview_bridge_closure_safe_test.dart: runs the
// real flutter_inappwebview bridge script of each platform (extracted from the
// native sources by the Dart test, sent as JSON on stdin) in fresh node `vm`
// realms with a fake native transport, then checks that a callHandler
// reference captured by the app at parse time leaks nothing to page hooks.
//
// Each realm runs, in order: the bridge script (as native injects it), the app
// script (captures callHandler bound to the bridge, plus its own primitives),
// the attacker script (hooks every page-reachable primitive and records what
// it sees through __leak). Fakes of the native side live in the HOST realm, so
// the attacker's hooks on the page realm's intrinsics never touch them; host
// JSON.stringify of a posted message still walks the page realm's prototype
// chains (toJSON lookups) like the native serializers do.

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createContext, runInContext } from 'node:vm';

const payload = JSON.parse(readFileSync(0, 'utf8'));
const LOCK = payload.lockName;
const SECRET = 'secret_' + '9f3a6c1e5b7d2f80a4c6e8b0d2f4a6c8';
const ARG = 'arg-71c3e9a5';
const ARG_VALUE = 'v-2d8b4f60';
const TOKEN = 'a3f1c9e7b5d3f1a9c7e5b3d1f9a7c5e3b1d9f7a5c3e1b9d7f5a3c1e9b7d5f3a1';
const ARGS_JSON = '["' + ARG + '",{"k":"' + ARG_VALUE + '"}]';

const flush = () => new Promise((resolve) => setImmediate(resolve));

// ---- leak scanner (host realm; never invokes page getters) -----------------
// Own data properties of `value` as [key, value] pairs. Accessors are skipped
// (reading them would run page code); a proxy that throws yields nothing.
function ownDataEntries(value) {
  let keys;
  try {
    keys = Reflect.ownKeys(value);
  } catch {
    return [];
  }
  const entries = [];
  for (const key of keys) {
    let desc;
    try {
      desc = Reflect.getOwnPropertyDescriptor(value, key);
    } catch {
      continue;
    }
    if (desc && Object.hasOwn(desc, 'value')) entries.push([key, desc.value]);
  }
  return entries;
}

function findLeaks(leaks, needles, objects) {
  const hits = [];
  const seen = new Set();
  const visit = (value, path) => {
    if (typeof value === 'string') {
      for (const needle of needles.filter((n) => value.includes(n))) {
        hits.push(path + ' contains ' + needle);
      }
      return;
    }
    if (value === null || (typeof value !== 'object' && typeof value !== 'function')) return;
    if (objects.includes(value)) hits.push(path + ' is an app argument object');
    if (seen.has(value) || typeof value === 'function') return;
    seen.add(value);
    for (const [key, child] of ownDataEntries(value)) visit(child, path + '.' + String(key));
  };
  leaks.forEach(([tag, values], i) => visit(values, 'leak#' + i + '(' + tag + ')'));
  return hits;
}

// ---- realm setup -----------------------------------------------------------
function makeRealm({ top = null, setup = () => {} } = {}) {
  const leaks = [];
  const sandbox = {};
  const ctx = createContext(sandbox);
  const global = runInContext('globalThis', ctx);
  global.__leak = (tag, ...values) => {
    leaks.push([tag, values]);
  };
  runInContext(
    `(function() {
      'use strict';
      Object.defineProperty(globalThis, 'window', { value: globalThis, writable: false, configurable: false });
      var listeners = Object.create(null);
      globalThis.addEventListener = function(type, fn, options) {
        var once = options != null && options.once === true;
        (listeners[type] = listeners[type] || []).push({ fn: fn, once: once });
      };
      globalThis.dispatchEvent = function(event) {
        var list = listeners[event.type] || [];
        listeners[event.type] = list.filter(function(l) { return !l.once; });
        list.forEach(function(l) { l.fn(event); });
        return true;
      };
      globalThis.Event = function Event(type) { this.type = type; };
      var nextTimer = 0;
      globalThis.setTimeout = function() { return ++nextTimer; };
      globalThis._flutter_inappwebview_windowId = 7;
    })();`,
    ctx,
  );
  // Read-only like the real window.top.
  Object.defineProperty(global, 'top', {
    value: top === null ? global : top.global,
    writable: false,
    configurable: false,
  });
  setup(global);
  const realm = {
    ctx,
    global,
    leaks,
    run: (code) => runInContext(code, ctx),
  };
  return realm;
}

// App script: runs right after the bridge script, before any untrusted code.
// It keeps its own data in a closure and captures what it needs, as the real
// card / EPUB host scripts do.
const APP_SCRIPT = `(function() {
  'use strict';
  var bridge = window.flutter_inappwebview;
  var ch = bridge.callHandler.bind(bridge);
  var then = Function.prototype.call.bind(Promise.prototype.then);
  var argObject = { k: '${ARG_VALUE}' };
  var results = Object.create(null);
  var app = Object.create(null);
  app.argObject = argObject;
  app.results = results;
  app.rawCallHandler = bridge.callHandler;
  app.callSecret = function() { return ch('${SECRET}', '${ARG}', argObject); };
  app.lock = function(slot) {
    var p = ch('${LOCK}');
    results[slot] = 'pending';
    then(p, function(v) { results[slot] = v; }, function(e) { results[slot] = 'rejected'; });
  };
  return app;
})()`;

// Attacker script: an untrusted page script running after the bridge and the
// app. Sloppy mode on purpose (it probes .caller / .arguments).
const ATTACKER_COMMON = `(function() {
  var leak = __leak;
  var R = Reflect.apply;
  var D = Object.defineProperty;
  var setProto = Object.setPrototypeOf;
  var nul = function(o) { setProto(o, null); return o; };
  var OP = Object.prototype, AP = Array.prototype, FP = Function.prototype;
  var OrigPromise = Promise;
  function wrap(obj, name, tag) {
    var orig = obj[name];
    D(obj, name, nul({ value: function() { leak(tag, this, arguments); return R(orig, this, arguments); }, writable: true, configurable: true }));
  }
  wrap(JSON, 'stringify', 'JSON.stringify');
  var arrayMethods = ['slice', 'push', 'join', 'map', 'concat', 'forEach', 'filter', 'reduce', 'indexOf', 'splice', 'unshift', 'pop', 'shift'];
  for (var i = 0; i < arrayMethods.length; i++) { wrap(AP, arrayMethods[i], 'Array.prototype.' + arrayMethods[i]); }
  wrap(OrigPromise.prototype, 'then', 'Promise.prototype.then');
  wrap(OrigPromise, 'resolve', 'Promise.resolve');
  wrap(Object, 'create', 'Object.create');
  wrap(Object, 'defineProperty', 'Object.defineProperty');
  wrap(FP, 'call', 'Function.prototype.call');
  wrap(FP, 'apply', 'Function.prototype.apply');
  wrap(FP, 'bind', 'Function.prototype.bind');
  var hooked = ['handlerName', '_callHandlerID', 'args', 'body', 'name', 'message', '_fushiBridgeToken', '_bridgeSecret', '_windowId', '_isMainFrame', 'depth', 'value', 'once', 'k', 'resolve', 'reject'];
  for (var n = 0; n < 12; n++) { hooked[hooked.length] = '' + n; }
  function hook(target, key, label) {
    D(target, key, nul({
      get: function() { leak('get ' + label + '.' + key, this); return undefined; },
      set: function(v) { leak('set ' + label + '.' + key, this, v); D(this, key, nul({ value: v, writable: true, enumerable: true, configurable: true })); },
      configurable: true,
    }));
  }
  for (var h = 0; h < hooked.length; h++) { hook(OP, hooked[h], 'Object.prototype'); }
  for (var a = 0; a < 12; a++) { hook(AP, '' + a, 'Array.prototype'); }
  var toJSONGetter = function(label) {
    return nul({ get: function() { leak(label + '.toJSON', this); return undefined; }, configurable: true });
  };
  D(OP, 'toJSON', toJSONGetter('Object.prototype'));
  D(AP, 'toJSON', toJSONGetter('Array.prototype'));
  D(OrigPromise.prototype, 'constructor', nul({ get: function() { leak('Promise.prototype.constructor', this); return OrigPromise; }, configurable: true }));
  D(OrigPromise, Symbol.species, nul({ get: function() { leak('Promise[Symbol.species]', this); return OrigPromise; }, configurable: true }));
  var FakePromise = function(executor) { leak('window.Promise', executor); return new OrigPromise(executor); };
  FakePromise.prototype = OrigPromise.prototype;
  FakePromise.resolve = function(v) { leak('window.Promise.resolve', v); return OrigPromise.resolve(v); };
  window.Promise = FakePromise;
  var origSetTimeout = window.setTimeout;
  window.setTimeout = function() { leak('window.setTimeout', arguments); return R(origSetTimeout, window, arguments); };
  var origAddEventListener = window.addEventListener;
  window.addEventListener = function() { leak('window.addEventListener', arguments); return R(origAddEventListener, window, arguments); };
  // .caller / .arguments probes, reached while a call reads window._flutter_inappwebview_windowId.
  var windowId = window._flutter_inappwebview_windowId;
  D(window, '_flutter_inappwebview_windowId', nul({ get: function probe() {
    leak('windowId getter caller', probe.caller);
    try { leak('callHandler.arguments', window.flutter_inappwebview.callHandler.arguments); } catch (e) {}
    try { leak('callHandler.caller', window.flutter_inappwebview.callHandler.caller); } catch (e) {}
    return windowId;
  }, configurable: true }));
  // Self-check probes: prove the hooks are live (a vacuous attacker would pass).
  JSON.stringify({ probe: 'probe-json-stringify' });
  ({}).handlerName = 'probe-object-setter';
})();`;

const PROBES = ['probe-json-stringify', 'probe-object-setter'];

function attack(realm, extra = '') {
  realm.run(ATTACKER_COMMON);
  if (extra) realm.run(extra);
  for (const probe of PROBES) {
    assert.ok(
      findLeaks(realm.leaks, [probe], []).length > 0,
      'attacker hook self-check failed for ' + probe,
    );
  }
}

function assertNoLeaks(realm, label, extraNeedles = []) {
  const needles = [SECRET, ARG, ARG_VALUE, TOKEN, ...extraNeedles];
  const hits = findLeaks(realm.leaks, needles, realm.appObjects || []);
  assert.deepEqual(hits, [], label + ': attacker observed call data');
}

function assertStrict(realm, label) {
  // Strict functions expose the realm's %ThrowTypeError% as .caller.
  assert.throws(
    () => realm.global.flutter_inappwebview.callHandler.caller,
    (e) => e !== null && typeof e === 'object' && e.name === 'TypeError',
    label + ': callHandler must be a strict-mode function',
  );
}

function plain(value) {
  return JSON.parse(JSON.stringify(value));
}

// ---- Windows (WebView2 chrome.webview.postMessage) -------------------------
async function windowsScenario() {
  class WebView2Bridge {
    constructor(log) {
      this.log = log;
    }
  }
  WebView2Bridge.prototype.postMessage = function(message) {
    // WebView2 serializes with V8's JSON (toJSON lookups on the real chain).
    this.log.push(JSON.parse(JSON.stringify(message)));
  };

  async function realmWith({ top = null } = {}) {
    const log = [];
    const realm = makeRealm({
      top,
      setup: (g) => {
        g.chrome = { webview: new WebView2Bridge(log) };
      },
    });
    realm.log = log;
    realm.run(payload.windows);
    realm.app = realm.run(APP_SCRIPT);
    realm.appObjects = [realm.app.argObject];
    return realm;
  }

  const realm = await realmWith();
  assertStrict(realm, 'windows');
  attack(
    realm,
    `(function() {
      var leak = __leak;
      var webview = window.chrome.webview;
      var proto = Object.getPrototypeOf(webview);
      var orig = proto.postMessage;
      proto.postMessage = function(m) { leak('proto postMessage', m); return Reflect.apply(orig, this, arguments); };
      webview.postMessage = function(m) { leak('own postMessage', m); };
      window.chrome = { webview: { postMessage: function(m) { leak('replaced chrome.webview', m); } } };
    })();`,
  );

  // Unlocked call.
  realm.app.callSecret();
  assert.equal(realm.log.length, 1);
  assert.deepEqual(realm.log[0], {
    name: 'callHandler',
    body: { handlerName: SECRET, _callHandlerID: realm.log[0].body._callHandlerID, args: ARGS_JSON },
  });
  assert.equal(typeof realm.log[0].body._callHandlerID, 'number');

  // Lock: request posted, a call issued while in flight is queued, then
  // flushed with the token once native answers.
  realm.app.lock('first');
  assert.equal(realm.log.length, 2);
  assert.equal(realm.log[1].name, LOCK);
  const lockId = realm.log[1].body._callHandlerID;
  assert.deepEqual(realm.log[1], { name: LOCK, body: { _callHandlerID: lockId } });
  realm.app.callSecret();
  assert.equal(realm.log.length, 2, 'call during the lock request must be queued');
  realm.global.flutter_inappwebview._fushiLockResult(lockId + 1000, TOKEN);
  assert.equal(realm.log.length, 2, 'a reply for another id must be ignored');
  realm.global.flutter_inappwebview._fushiLockResult(lockId, TOKEN);
  await flush();
  assert.equal(realm.app.results.first, 'fushi-bridge-locked-v1');
  assert.equal(realm.log.length, 3);
  assert.deepEqual(realm.log[2].body, {
    handlerName: SECRET,
    _callHandlerID: realm.log[2].body._callHandlerID,
    args: ARGS_JSON,
    _fushiBridgeToken: TOKEN,
  });

  // Locked call carries the token.
  realm.app.callSecret();
  assert.equal(realm.log.length, 4);
  assert.equal(realm.log[3].body._fushiBridgeToken, TOKEN);
  assert.equal(realm.log[3].body.handlerName, SECRET);
  assert.equal(realm.log[3].body.args, ARGS_JSON);

  // A second lock request is refused locally (nothing posted).
  realm.app.lock('second');
  await flush();
  assert.equal(realm.app.results.second, false);
  assert.equal(realm.log.length, 4);
  assertNoLeaks(realm, 'windows');

  // Native refusal: false, queued calls go out tokenless, no later lock.
  const refused = await realmWith();
  attack(refused);
  refused.app.lock('first');
  refused.app.callSecret();
  refused.global.flutter_inappwebview._fushiLockResult(refused.log[0].body._callHandlerID, false);
  await flush();
  assert.equal(refused.app.results.first, false);
  assert.equal(refused.log.length, 2);
  assert.equal('_fushiBridgeToken' in refused.log[1].body, false);
  refused.app.lock('second');
  await flush();
  assert.equal(refused.app.results.second, false);
  assert.equal(refused.log.length, 2);
  assertNoLeaks(refused, 'windows refused');

  // Only the top frame may lock.
  const sub = await realmWith({ top: realm });
  attack(sub);
  sub.app.lock('first');
  await flush();
  assert.equal(sub.app.results.first, false);
  assert.equal(sub.log.length, 0);
  sub.app.callSecret();
  assert.equal(sub.log.length, 1);
  assert.equal(sub.log[0].body.handlerName, SECRET);
  assertNoLeaks(sub, 'windows subframe');
  console.log('[windows] ok');
}

// ---- WebKit fakes (iOS / macOS / Linux) -------------------------------------
function makeWebKit(log, { withReply = false } = {}) {
  const genuine = new WeakSet();
  const pending = [];
  class UserMessageHandler {
    constructor(name) {
      this.handlerName = name;
      genuine.add(this);
    }
  }
  // Defined on the prototype, as WebKit's UserMessageHandler.prototype.postMessage.
  UserMessageHandler.prototype.postMessage = function(body) {
    if (!genuine.has(this)) throw new TypeError('Illegal invocation');
    log.push({ handler: this.handlerName, body: JSON.parse(JSON.stringify(body)) });
    if (withReply) {
      return new log.Promise((resolve) => pending.push(resolve));
    }
    return undefined;
  };
  const handlers = {};
  for (const name of ['callHandler', 'consoleLog', 'onFindResultReceived']) {
    handlers[name] = new UserMessageHandler(name);
  }
  return { webkit: { messageHandlers: handlers }, pending, UserMessageHandler };
}

const WEBKIT_ATTACK = `(function() {
  var leak = __leak;
  var handler = window.webkit.messageHandlers.callHandler;
  var proto = Object.getPrototypeOf(handler);
  var current = proto.postMessage;
  window.__savedPost = current;
  // Own properties on the function a bridge may have captured.
  current.call = function() { leak('postMessage.call', this, arguments); };
  current.apply = function() { leak('postMessage.apply', this, arguments); };
  proto.postMessage = function(body) { leak('proto postMessage', this, body); return Reflect.apply(current, this, arguments); };
  Object.defineProperty(handler, 'postMessage', { value: function(body) { leak('own postMessage', body); }, writable: true, configurable: true });
  window.webkit = { messageHandlers: { callHandler: { postMessage: function(body) { leak('replaced webkit', body); } } } };
})();`;

// ---- iOS / macOS -------------------------------------------------------------
async function appleScenario(platform) {
  const log = [];
  let webkitFake;
  const realm = makeRealm({
    setup: (g) => {
      webkitFake = makeWebKit(log);
      g.webkit = webkitFake.webkit;
    },
  });
  realm.run(payload[platform]);
  realm.app = realm.run(APP_SCRIPT);
  // A plugin script (console / find) posting through the wrapped prototype.
  const pluginPost = realm.run(`(function() {
    'use strict';
    var handlers = window.webkit.messageHandlers;
    var post = Function.prototype.call.bind(Object.getPrototypeOf(handlers.consoleLog).postMessage);
    var consoleLog = handlers.consoleLog;
    var body = { message: 'console-message' };
    return function() { post(consoleLog, body); };
  })()`);
  realm.appObjects = [realm.app.argObject];
  assertStrict(realm, platform);
  attack(realm, WEBKIT_ATTACK);

  const reply = (id, value) => realm.global.flutter_inappwebview[id].resolve(value);

  realm.app.callSecret();
  assert.equal(log.length, 1);
  assert.deepEqual(log[0], {
    handler: 'callHandler',
    body: { handlerName: SECRET, _callHandlerID: log[0].body._callHandlerID, args: ARGS_JSON, _windowId: 7 },
  });

  realm.app.lock('first');
  assert.equal(log.length, 2);
  assert.equal(log[1].body.handlerName, LOCK);
  assert.equal(log[1].body.args, '[]');
  reply(log[1].body._callHandlerID, TOKEN);
  await flush();
  assert.equal(realm.app.results.first, 'fushi-bridge-locked-v1');

  realm.app.callSecret();
  assert.equal(log.length, 3);
  assert.deepEqual(log[2].body, {
    handlerName: SECRET,
    _callHandlerID: log[2].body._callHandlerID,
    args: ARGS_JSON,
    _windowId: 7,
    _fushiBridgeToken: TOKEN,
  });

  // Plugin scripts posting directly get the token too (prototype wrapper).
  pluginPost();
  assert.equal(log.length, 4);
  assert.deepEqual(log[3], { handler: 'consoleLog', body: { message: 'console-message', _fushiBridgeToken: TOKEN } });

  // Second lock: native refuses (false); the held token stays.
  realm.app.lock('second');
  assert.equal(log.length, 5);
  assert.equal(log[4].body._fushiBridgeToken, TOKEN);
  reply(log[4].body._callHandlerID, false);
  await flush();
  assert.equal(realm.app.results.second, false);
  realm.app.callSecret();
  assert.equal(log[5].body._fushiBridgeToken, TOKEN);

  // The token-attaching wrapper hands the token only to the genuine native
  // postMessage, which rejects a foreign receiver (WebKit's brand check).
  const posted = log.length;
  realm.run(`(function() {
    var fake = new Proxy({}, { get: function(t, k) { __leak('proxy get', k); return undefined; } });
    try { Reflect.apply(window.__savedPost, fake, [{ x: 1 }]); __leak('foreign receiver accepted'); } catch (e) {}
  })()`);
  assert.equal(log.length, posted);
  assert.deepEqual(findLeaks(realm.leaks, ['foreign receiver accepted'], []), []);
  assertNoLeaks(realm, platform);

  // Short / non-string token: lock refused, calls stay tokenless.
  const log2 = [];
  const other = makeRealm({ setup: (g) => { g.webkit = makeWebKit(log2).webkit; } });
  other.run(payload[platform]);
  other.app = other.run(APP_SCRIPT);
  other.appObjects = [other.app.argObject];
  attack(other, WEBKIT_ATTACK);
  other.app.lock('first');
  other.global.flutter_inappwebview[log2[0].body._callHandlerID].resolve('short');
  await flush();
  assert.equal(other.app.results.first, false);
  other.app.callSecret();
  assert.equal('_fushiBridgeToken' in log2[1].body, false);
  assertNoLeaks(other, platform + ' refused');
  console.log('[' + platform + '] ok');
}

// ---- Linux (WebKitGTK with_reply) ------------------------------------------
async function linuxScenario() {
  const log = [];
  let fake;
  const realm = makeRealm({
    setup: (g) => {
      // with_reply promises are created with the page realm's intrinsic Promise.
      log.Promise = g.Promise;
      fake = makeWebKit(log, { withReply: true });
      g.webkit = fake.webkit;
    },
  });
  realm.run(payload.linux);
  realm.app = realm.run(APP_SCRIPT);
  realm.appObjects = [realm.app.argObject];
  assertStrict(realm, 'linux');
  attack(realm, WEBKIT_ATTACK);
  const secret = payload.linuxBridgeSecret;
  const expected = (handlerName, args, token) => ({
    handler: 'callHandler',
    body: { handlerName, _bridgeSecret: secret, args, _windowId: 7, _isMainFrame: true, _fushiBridgeToken: token },
  });

  realm.app.callSecret();
  assert.deepEqual(log[0], expected(SECRET, ARGS_JSON, null));

  realm.app.lock('first');
  assert.deepEqual(log[1], expected(LOCK, '[]', null));
  fake.pending[1](JSON.stringify(TOKEN));
  await flush();
  await flush();
  assert.equal(realm.app.results.first, 'fushi-bridge-locked-v1');

  realm.app.callSecret();
  assert.deepEqual(log[2], expected(SECRET, ARGS_JSON, TOKEN));

  // Second lock: native refuses; the token is kept.
  realm.app.lock('second');
  assert.deepEqual(log[3], expected(LOCK, '[]', TOKEN));
  fake.pending[3]('false');
  await flush();
  await flush();
  assert.equal(realm.app.results.second, false);
  realm.app.callSecret();
  assert.deepEqual(log[4], expected(SECRET, ARGS_JSON, TOKEN));
  assertNoLeaks(realm, 'linux', [secret]);

  // WebKit 2.52 delivers an OBJECT reply with every value undefined, so native
  // replies with JSON text and the bridge parses it before the caller sees it.
  const replyLog = [];
  let replyFake;
  const page = makeRealm({
    setup: (g) => {
      replyLog.Promise = g.Promise;
      replyFake = makeWebKit(replyLog, { withReply: true });
      g.webkit = replyFake.webkit;
    },
  });
  page.run(payload.linux);
  page.run(`window.__replies = [];
    ['mineEntry', 'duplicateCheck', 'openLink', 'copySentence'].forEach(function(name) {
      window.flutter_inappwebview.callHandler(name).then(function(v) { window.__replies.push(v); });
    });`);
  replyFake.pending[0]('{"ankiConnect":true,"noteId":1766000000000,"nested":[1,{"ok":true}]}');
  replyFake.pending[1]('true');
  replyFake.pending[2]('null');
  replyFake.pending[3]('"text"');
  await flush();
  assert.deepEqual(plain(page.global.__replies), [
    { ankiConnect: true, noteId: 1766000000000, nested: [1, { ok: true }] },
    true,
    null,
    'text',
  ]);
  console.log('[linux] ok');
}

// ---- Android (Java bridge object) ------------------------------------------
async function androidScenario() {
  function javaBridge(log, label) {
    let locked = null;
    // Java methods exposed by addJavascriptInterface (host functions here).
    return {
      _callHandler(handlerName, id, argsJson) {
        log.push({ frame: label, method: '_callHandler', args: [handlerName, id, argsJson] });
      },
      _fushiCallHandler(handlerName, id, argsJson, token) {
        log.push({ frame: label, method: '_fushiCallHandler', args: [handlerName, id, argsJson, token] });
      },
      _hideContextMenu() {
        log.push({ frame: label, method: '_hideContextMenu', args: [] });
      },
      _fushiHideContextMenu(token) {
        log.push({ frame: label, method: '_fushiHideContextMenu', args: [token] });
      },
      _fushiLockBridge() {
        log.push({ frame: label, method: '_fushiLockBridge', args: [] });
        if (locked !== null) return null;
        locked = TOKEN;
        return TOKEN;
      },
    };
  }
  const ANDROID_ATTACK = `(function() {
    var leak = __leak;
    var b = window.flutter_inappwebview;
    var names = ['_callHandler', '_fushiCallHandler', '_hideContextMenu', '_fushiHideContextMenu', '_fushiLockBridge', '_fushiInvoke', '_fushiHideContextMenuCall'];
    for (var i = 0; i < names.length; i++) {
      (function(name) {
        var orig = b[name];
        if (typeof orig === 'function') { orig.call = function() { leak(name + '.call', arguments); }; }
        b[name] = function() { leak('bridge.' + name, arguments); };
      })(names[i]);
    }
    try {
      var t = window.top.flutter_inappwebview;
      if (t !== b) {
        t._fushiInvoke = function() { leak('top._fushiInvoke', arguments); };
        t._callHandler = function() { leak('top._callHandler', arguments); };
      }
    } catch (e) {}
  })();`;

  const log = [];
  const top = makeRealm({
    setup: (g) => {
      g.flutter_inappwebview = javaBridge(log, 'top');
    },
  });
  top.run(payload.android);
  top.app = top.run(APP_SCRIPT);
  top.appObjects = [top.app.argObject];
  assertStrict(top, 'android');

  // Same-origin subframe with its own Java object (forwards through the top).
  const subLog = [];
  const sub = makeRealm({
    top,
    setup: (g) => {
      g.flutter_inappwebview = javaBridge(subLog, 'sub');
    },
  });
  sub.run(payload.android);
  sub.app = sub.run(APP_SCRIPT);
  sub.appObjects = [sub.app.argObject];
  // Subframe without a Java object (second branch of the bridge script).
  const bare = makeRealm({ top });
  bare.run(payload.android);
  bare.app = bare.run(APP_SCRIPT);
  bare.appObjects = [bare.app.argObject];

  for (const realm of [top, sub, bare]) {
    attack(realm, ANDROID_ATTACK);
  }

  top.app.callSecret();
  assert.deepEqual(plain(log), [
    { frame: 'top', method: '_callHandler', args: [SECRET, log[0].args[1], ARGS_JSON] },
  ]);

  // Lock waits for platform-ready (BUG-3762).
  top.app.lock('first');
  await flush();
  assert.equal(top.app.results.first, 'pending');
  assert.equal(log.length, 1);
  top.run(payload.androidPlatformReady);
  await flush();
  assert.equal(top.app.results.first, 'fushi-bridge-locked-v1');
  assert.equal(log[1].method, '_fushiLockBridge');

  top.app.callSecret();
  assert.deepEqual(plain(log[2]), {
    frame: 'top',
    method: '_fushiCallHandler',
    args: [SECRET, log[2].args[1], ARGS_JSON, TOKEN],
  });

  // Second lock resolves false without asking native.
  top.app.lock('second');
  await flush();
  assert.equal(top.app.results.second, false);
  assert.equal(log.length, 3);

  // Subframes: the call reaches the TOP Java object with the token.
  sub.app.callSecret();
  assert.deepEqual(plain(log[3]), {
    frame: 'top',
    method: '_fushiCallHandler',
    args: [SECRET, log[3].args[1], ARGS_JSON, TOKEN],
  });
  assert.equal(subLog.length, 0);
  bare.app.callSecret();
  assert.deepEqual(plain(log[4]), {
    frame: 'top',
    method: '_fushiCallHandler',
    args: [SECRET, log[4].args[1], ARGS_JSON, TOKEN],
  });
  sub.app.lock('first');
  bare.app.lock('first');
  await flush();
  assert.equal(sub.app.results.first, false);
  assert.equal(bare.app.results.first, false);
  assert.equal(log.length, 5);

  for (const [name, realm] of Object.entries({ top, sub, bare })) {
    assertNoLeaks(realm, 'android ' + name);
  }
  console.log('[android] ok');
}

await windowsScenario();
await appleScenario('ios');
await appleScenario('macos');
await linuxScenario();
await androidScenario();
console.log('all assertions passed');
