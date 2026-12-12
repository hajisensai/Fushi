// Behaviour harness for webview_bridge_capability.dart (BUG-5962). Payload on stdin:
// { core, coreOtherDoc, secret, keyHandler, docUrl, corePrefixed?, prefixedArm?, prefixedSkip? }.
// Prints one JSON line per scenario and exits non-zero on the first failed assertion.
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

const payload = JSON.parse(readFileSync(0, 'utf8'));
const { core, coreOtherDoc, secret, keyHandler, docUrl } = payload;
const { corePrefixed = null, prefixedArm = [], prefixedSkip = [] } = payload;

function fail(msg) {
  console.log(JSON.stringify({ ok: false, msg }));
  process.exit(1);
}
function check(cond, msg) { if (!cond) fail(msg); }

// A minimal DOM realm. Classes live in the realm so page scripts can patch them; the host
// keeps the realm's original defineProperty to mint trusted events.
const DOM = `
var listeners = [];
function EventTarget() {}
EventTarget.prototype.addEventListener = function(type, fn, opts) {
  var capture = opts === true || (opts && opts.capture === true);
  listeners.push({ target: this, type: type, fn: fn, capture: capture });
};
function Event(type) { this._type = type; this._prevented = false; this._stopped = false; }
Object.defineProperty(Event.prototype, 'type', { get: function(){ return this._type; }, configurable: true });
Object.defineProperty(Event.prototype, 'target', { get: function(){ return this._target || null; }, configurable: true });
Object.defineProperty(Event.prototype, 'defaultPrevented', { get: function(){ return this._prevented; }, configurable: true });
Event.prototype.preventDefault = function(){ this._prevented = true; };
Event.prototype.stopImmediatePropagation = function(){ this._stopped = true; };
function KeyboardEvent(type) { Event.call(this, type); }
KeyboardEvent.prototype = Object.create(Event.prototype);
['key', 'code'].forEach(function(n){
  Object.defineProperty(KeyboardEvent.prototype, n, { get: function(){ return this['_' + n] || ''; }, configurable: true });
});
['repeat', 'isComposing', 'ctrlKey', 'shiftKey', 'altKey', 'metaKey'].forEach(function(n){
  Object.defineProperty(KeyboardEvent.prototype, n, { get: function(){ return !!this['_' + n]; }, configurable: true });
});
function Element(tag) { this._tag = tag; this._editable = false; this._focusVisible = false; this._sel = ''; }
Object.defineProperty(Element.prototype, 'tagName', { get: function(){ return this._tag; }, configurable: true });
Element.prototype.matches = function(sel){
  if (sel === ':focus-visible') return this._focusVisible;
  return this._sel !== '' && sel.indexOf(this._sel) >= 0;
};
function HTMLElement(tag) { Element.call(this, tag); }
HTMLElement.prototype = Object.create(Element.prototype);
Object.defineProperty(HTMLElement.prototype, 'isContentEditable', { get: function(){ return this._editable; }, configurable: true });
function UserActivation() {}
Object.defineProperty(UserActivation.prototype, 'isActive', { get: function(){ return __active.value; }, configurable: true });
var __ua = new UserActivation();
function Navigator() {}
Object.defineProperty(Navigator.prototype, 'userActivation', { get: function(){ return __ua; }, configurable: true });
function ServiceWorkerContainer() {}
ServiceWorkerContainer.prototype.register = function(){ return Promise.resolve('registered'); };
var navigator = new Navigator();
navigator.serviceWorker = new ServiceWorkerContainer();
var window = this;
Object.setPrototypeOf(window, EventTarget.prototype);
window.top = window;
window.KeyboardEvent = KeyboardEvent; window.Event = Event; window.EventTarget = EventTarget;
window.Element = Element; window.HTMLElement = HTMLElement; window.Navigator = Navigator;
window.ServiceWorkerContainer = ServiceWorkerContainer; window.navigator = navigator;
window.__listeners = listeners;
window.__origDefine = Object.defineProperty;
`;

function makeRealm(href) {
  const sent = [];
  const active = { value: false };
  const ctx = {
    location: { href },
    setTimeout, clearTimeout,
    __active: active,
  };
  vm.createContext(ctx);
  vm.runInContext(DOM, ctx);
  // The plugin bridge (closure-safe since BUG-5959): records what reaches native.
  const bridge = vm.runInContext('({})', ctx);
  bridge.callHandler = function(name, ...args) {
    // A JSON round trip, as the native transports serialize the arguments.
    sent.push({ name, args: JSON.parse(JSON.stringify(args)) });
    return Promise.resolve(null);
  };
  ctx.flutter_inappwebview = bridge;
  const listeners = ctx.__listeners;
  const realmGlobal = vm.runInContext('this', ctx);
  const define = ctx.__origDefine;
  const KeyboardEventCtor = ctx.KeyboardEvent;
  const EventCtor = ctx.Event;
  function dispatch(type, init = {}, { trusted = true, keyboard = false } = {}) {
    const e = keyboard ? new KeyboardEventCtor(type) : new EventCtor(type);
    for (const k of Object.keys(init)) e['_' + k] = init[k];
    define(e, 'isTrusted', { value: trusted, enumerable: true, configurable: false, writable: false });
    for (const l of listeners.slice()) {
      if (l.type !== type || l.target !== realmGlobal || !l.capture) continue;
      Reflect.apply(l.fn, realmGlobal, [e]);
      if (e._stopped) break;
    }
    return e;
  }
  return { ctx, sent, active, dispatch };
}

// Everything a page can hook after the document-start script ran. Hooks record every value
// they see so the test can look for the secret.
const ATTACK = `
var seen = [];
var R = Reflect.apply;
var S = String;
function note(){ for (var i = 0; i < arguments.length; i++) { try { seen[seen.length] = S(arguments[i]); } catch (e) {} } }
function hook(obj, name){
  var o = obj[name];
  obj[name] = function(){ R(note, null, arguments); return R(o, this, arguments); };
}
hook(JSON, 'stringify');
hook(JSON, 'parse');
['call', 'apply', 'bind'].forEach(function(n){ hook(Function.prototype, n); });
['push', 'indexOf', 'join', 'slice', 'concat'].forEach(function(n){ hook(Array.prototype, n); });
['toUpperCase', 'indexOf', 'substring', 'concat'].forEach(function(n){ hook(String.prototype, n); });
Object.defineProperty(Object.prototype, 'toJSON', { configurable: true, get: function(){ note(this && this.href); return undefined; } });
Object.defineProperty(Object.prototype, 'kind', { configurable: true, get: function(){ return 'lookup'; }, set: function(v){ note(v); } });
// Spoof the key of every trusted event and try to steal the handler name.
Object.defineProperty(KeyboardEvent.prototype, 'key', { configurable: true, get: function(){ return 'Delete'; } });
Object.defineProperty(KeyboardEvent.prototype, 'code', { configurable: true, get: function(){ return 'Delete'; } });
hook(window.flutter_inappwebview, 'callHandler');
window.setTimeout = function(f, t){ note(f); return 0; };
Date.now = function(){ return 0; };
EventTarget.prototype.addEventListener = function(){ R(note, null, arguments); };
var tamper = {};
['__fushiSrsGated', '__fushiSrsSetBridgeKeys', '__fushiSrsCapabilityArmed'].forEach(function(n){
  try { window[n] = function(){ return 'replaced'; }; } catch (e) { tamper[n] = 'write threw'; }
  try { delete window[n]; } catch (e) { tamper[n + '.delete'] = 'threw'; }
});
var names = Object.getOwnPropertyNames(window).join(',');
var src = '';
try { src = String(window.__fushiSrsGated) + String(window.__fushiSrsSetBridgeKeys); } catch (e) {}
var caller = null;
try { caller = window.__fushiSrsGated.caller; } catch (e) { caller = 'threw'; }
({ names: names, src: src, caller: String(caller), tamper: tamper, seen: seen });
`;

function leaked(realm, extra = []) {
  const hay = [...vm.runInContext('seen', realm.ctx), ...extra];
  return hay.filter((s) => typeof s === 'string' && s.includes(secret));
}

const result = {};

// 1. Arms on the shell document; nothing reaches native without the secret, and a page that
//    hooks everything learns nothing.
{
  const r = makeRealm(docUrl + '#frag');
  vm.runInContext(core, r.ctx);
  check(vm.runInContext('window.__fushiSrsCapabilityArmed', r.ctx) === true, 'core did not arm on the shell URL');
  const atk = vm.runInContext(ATTACK, r.ctx);
  check(typeof vm.runInContext('window.__fushiSrsGated', r.ctx) === 'function', 'gate replaced/deleted');
  check(!atk.names.includes(secret), 'secret in a window property name');
  check(!atk.src.includes(secret), 'secret in gate source');
  check(atk.caller === 'threw', 'gate is not strict (.caller readable: ' + atk.caller + ')');

  // Gated call without any user input: refused.
  const g0 = vm.runInContext("window.__fushiSrsGated('onSrsCardLink', {kind: 'external', href: 'https://evil.invalid/'})", r.ctx);
  check(g0 === false, 'external link went through without a gesture');
  check(vm.runInContext("window.__fushiSrsGated('onSrsGesture', '{}')", r.ctx) === false, 'gesture without input');
  check(vm.runInContext("window.__fushiSrsGated('onNotGated', 'x')", r.ctx) === false, 'unknown handler accepted');
  // Synthetic (untrusted) click does not count.
  r.dispatch('click', {}, { trusted: false });
  check(vm.runInContext("window.__fushiSrsGated('onSrsCardLink', {kind: 'external', href: 'https://a.invalid/'})", r.ctx) === false, 'synthetic click granted activation');
  check(r.sent.length === 0, 'something reached native before any trusted input: ' + JSON.stringify(r.sent));

  // A trusted click: one external open, consumed. The gated calls run after the core's own
  // capture listener saw the event, as a page listener's would.
  r.dispatch('click');
  const first = vm.runInContext("window.__fushiSrsGated('onSrsCardLink', {kind: 'external', href: 'https://a.invalid/'})", r.ctx);
  const second = vm.runInContext("window.__fushiSrsGated('onSrsCardLink', {kind: 'external', href: 'https://b.invalid/'})", r.ctx);
  check(first === true, 'trusted click did not allow one external open');
  check(second === false, 'one activation opened twice');
  // Non-external link (lookup) only needs recent input.
  const lookup = vm.runInContext("window.__fushiSrsGated('onSrsCardLink', {kind: 'lookup', query: 'q'})", r.ctx);
  check(lookup === true, 'lookup after trusted input refused');
  check(r.sent.length === 2, 'expected exactly two native calls, got ' + JSON.stringify(r.sent));
  check(r.sent[0].name === 'onSrsCardLink__' + secret, 'wrong secret name: ' + r.sent[0].name);
  check(r.sent[0].args[0].href === 'https://a.invalid/' && r.sent[0].args[0].kind === 'external', 'args not copied: ' + JSON.stringify(r.sent[0].args));

  // Key bridge: trusted keydown with the real key, even though the page spoofed the getters.
  vm.runInContext("window.__fushiSrsSetBridgeKeys([' ', 'Enter'])", r.ctx);
  const before = r.sent.length;
  const ev = r.dispatch('keydown', { key: ' ', code: 'Space', target: undefined }, { keyboard: true });
  check(r.sent.length === before + 1, 'trusted Space not bridged');
  const keyCall = r.sent.at(-1);
  check(keyCall.name === keyHandler + '__' + secret && keyCall.args[0] === ' ', 'key bridged wrongly: ' + JSON.stringify(keyCall));
  check(ev._prevented === true && ev._stopped === true, 'bridged key not consumed');
  // Synthetic keydown: ignored.
  r.dispatch('keydown', { key: ' ', code: 'Space' }, { keyboard: true, trusted: false });
  check(r.sent.length === before + 1, 'synthetic keydown bridged');
  // Repeat / IME / editable target / focused control: not bridged.
  r.dispatch('keydown', { key: ' ', code: 'Space', repeat: true }, { keyboard: true });
  r.dispatch('keydown', { key: ' ', code: 'Space', isComposing: true }, { keyboard: true });
  const input = vm.runInContext("new HTMLElement('input')", r.ctx);
  r.dispatch('keydown', { key: ' ', code: 'Space', target: input }, { keyboard: true });
  const button = vm.runInContext("(function(){ var b = new HTMLElement('BUTTON'); b._sel = 'button'; b._focusVisible = true; return b; })()", r.ctx);
  r.dispatch('keydown', { key: 'Enter', code: 'Enter', target: button }, { keyboard: true });
  check(r.sent.length === before + 1, 'repeat/IME/editable/focused-control key bridged: ' + JSON.stringify(r.sent.slice(before)));
  // Unknown key: not bridged, not consumed.
  const other = r.dispatch('keydown', { key: 'x', code: 'KeyX' }, { keyboard: true });
  check(r.sent.length === before + 1 && other._prevented === false, 'unbound key bridged or consumed');
  // Popup-action keys (BUG-5968): only while a dictionary popup is visible; the flag the
  // host pushes lands in the closure, and the old always-on table stays as is.
  vm.runInContext("window.__fushiSrsSetBridgeKeys([' ', 'Enter'], ['Ctrl+Enter'])", r.ctx);
  const hidden = r.dispatch('keydown', { key: 'Enter', code: 'Enter', ctrlKey: true }, { keyboard: true });
  check(r.sent.length === before + 1 && hidden._prevented === false, 'popup key bridged while no popup is visible');
  vm.runInContext('window.__fushiDictionaryPopupVisible = true', r.ctx);
  check(vm.runInContext('window.__fushiDictionaryPopupVisible', r.ctx) === true, 'popup flag not readable back');
  const shown = r.dispatch('keydown', { key: 'Enter', code: 'Enter', ctrlKey: true }, { keyboard: true });
  check(r.sent.length === before + 2 && shown._prevented === true, 'popup key not bridged while a popup is visible');
  check(r.sent.at(-1).args[0] === 'Ctrl+Enter', 'popup key token wrong: ' + JSON.stringify(r.sent.at(-1)));
  vm.runInContext('window.__fushiDictionaryPopupVisible = false', r.ctx);
  r.dispatch('keydown', { key: 'Enter', code: 'Enter', ctrlKey: true }, { keyboard: true });
  check(r.sent.length === before + 2, 'popup key bridged after the popup closed');

  const leaks = leaked(r);
  check(leaks.length === 0, 'page hooks saw the secret: ' + JSON.stringify(leaks.slice(0, 3)));
  result.armed = { sent: r.sent.length };
}

// 2. Activation via navigator.userActivation (e.g. click inside an iframe) also counts, once.
{
  const r = makeRealm(docUrl);
  vm.runInContext(core, r.ctx);
  r.active.value = true;
  check(vm.runInContext("window.__fushiSrsGated('onSrsSourceLink', 'fushi://source/x')", r.ctx) === true, 'userActivation.isActive ignored');
  check(vm.runInContext("window.__fushiSrsGated('onSrsSourceLink', 'fushi://source/y')", r.ctx) === false, 'userActivation reused without a new trusted event');
  result.userActivation = true;
}

// 3. Another document (script navigated the view away): the core does not arm.
{
  const r = makeRealm('https://evil.invalid/');
  vm.runInContext(core, r.ctx);
  check(vm.runInContext("typeof window.__fushiSrsGated", r.ctx) === 'undefined', 'gate installed on a foreign document');
  check(vm.runInContext("typeof window.__fushiSrsCapabilityArmed", r.ctx) === 'undefined', 'armed on a foreign document');
  r.dispatch('keydown', { key: ' ', code: 'Space' }, { keyboard: true });
  check(r.sent.length === 0, 'foreign document reached native');
  result.foreign = true;
}

// 4. A script built for another document URL does not arm here either.
{
  const r = makeRealm(docUrl);
  vm.runInContext(coreOtherDoc, r.ctx);
  check(vm.runInContext("typeof window.__fushiSrsGated", r.ctx) === 'undefined', 'armed for the wrong document');
  result.otherDoc = true;
}

// 5. Service workers cannot register.
{
  const r = makeRealm(docUrl);
  vm.runInContext(core, r.ctx);
  vm.runInContext("ServiceWorkerContainer.prototype.register = function(){ return Promise.resolve('patched back'); };", r.ctx);
  const outcome = await vm.runInContext("navigator.serviceWorker.register('sw.js').then(function(){ return 'registered'; }, function(){ return 'rejected'; })", r.ctx);
  check(outcome === 'rejected', 'service worker registration not blocked: ' + outcome);
  result.serviceWorker = outcome;
}

// 6. Prefix arming (a WebView that loads several host documents): every document under a
//    prefix (fragment ignored) and the exact documentUrl arm; lookalikes do not. An armed
//    prefixed document still refuses gated calls without input and forwards with the secret.
if (corePrefixed !== null) {
  check(prefixedArm.length > 0 && prefixedSkip.length > 0, 'prefix scenario has no cases');
  for (const href of prefixedArm) {
    const r = makeRealm(href);
    vm.runInContext(corePrefixed, r.ctx);
    check(vm.runInContext('window.__fushiSrsCapabilityArmed', r.ctx) === true, 'prefixed core did not arm on ' + href);
    check(vm.runInContext("window.__fushiSrsGated('onSrsSourceLink', 'x')", r.ctx) === false, 'prefixed gate passed without input on ' + href);
    r.dispatch('click');
    check(vm.runInContext("window.__fushiSrsGated('onSrsSourceLink', 'x')", r.ctx) === true, 'prefixed gate refused a trusted click on ' + href);
    check(r.sent.length === 1 && r.sent[0].name === 'onSrsSourceLink__' + secret, 'prefixed gate forwarded wrongly: ' + JSON.stringify(r.sent));
  }
  for (const href of prefixedSkip) {
    const r = makeRealm(href);
    vm.runInContext(corePrefixed, r.ctx);
    check(vm.runInContext('typeof window.__fushiSrsGated', r.ctx) === 'undefined', 'prefixed core armed on ' + href);
    check(vm.runInContext('typeof window.__fushiSrsCapabilityArmed', r.ctx) === 'undefined', 'prefixed core marked armed on ' + href);
  }
  // A subframe under the prefix does not arm either.
  {
    const r = makeRealm(prefixedArm[0]);
    vm.runInContext('window.top = {};', r.ctx);
    vm.runInContext(corePrefixed, r.ctx);
    check(vm.runInContext('typeof window.__fushiSrsGated', r.ctx) === 'undefined', 'prefixed core armed in a subframe');
  }
  result.prefixed = { armed: prefixedArm.length, skipped: prefixedSkip.length };
}

console.log(JSON.stringify({ ok: true, result }));
