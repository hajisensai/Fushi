// 扩展不是 Dart 消费方。构建时从同一份枚举投影浏览器三种宿主，
// 并检查实际分发分支，禁止新增一个未登记、只在某个壳能用的方法。
import fs from 'node:fs';
import path from 'node:path';

function sameNames(label, expected, actual) {
  const missing = [...expected].filter(x => !actual.has(x));
  const extra = [...actual].filter(x => !expected.has(x));
  if (missing.length || extra.length) {
    throw new Error(label + ' missing [' + missing + '], unregistered [' + extra + ']');
  }
}

export function readBridges(source) {
  const body = source.split('enum PopupBridge {')[1]?.split(';')[0];
  if (!body) throw new Error('Missing PopupBridge enum');
  const rows = new Map();
  const rest = body.replace(/(\w+)\(\s*'(\w+)',\s*PopupBridgeGroup\.(\w+),\s*PopupExtensionRoute\.(none|all|local|content|relay|modal),?\s*\)/g,
    (_, id, name, group, route) => {
      if (rows.has(name) || id !== name || name === '_fushiLockBridge') {
        throw new Error('Duplicate, reserved or mismatched bridge name ' + name);
      }
      rows.set(name, { group, route });
      return '';
    });
  if (!rows.size || rest.replace(/[,\s]/g, '')) throw new Error('Unparsed PopupBridge rows: ' + rest.slice(0, 160));
  return rows;
}

function matches(text, pattern) {
  return new Set(Array.from(text.matchAll(pattern), m => m[1]));
}

// 弹窗 realm 的业务调用一律经 popup.js 的能力闸门 window.__fushiPopupBridge 发起，
// 宿主声明为 false 的方法才不会从 dict-media.js / selection.js / 浮窗宿主等旁路发出去。
// popup.js 自己只允许两处直接碰平台桥：闸门本身（转发 name）和 _fushiLockBridge 握手。
// 只跳过整行注释；行尾注释里写了调用会被当成违规，改注释写法即可（宁可误报不漏报）。
export function ungatedCalls(text, { gate = false } = {}) {
  const code = text.split('\n').filter(line => !/^\s*(\/\/|\/\*|\*)/.test(line)).join('\n');
  const bad = [];
  let forwards = 0;
  for (const [, receiver, rawArg] of code.matchAll(/([\w$.]*)\.callHandler\(\s*([^,)]*)/g)) {
    const arg = rawArg.trim();
    if (/(^|\.)__fushiPopupBridge$/.test(receiver)) continue;
    if (gate && arg === "'_fushiLockBridge'") continue;
    if (gate && receiver === 'window.flutter_inappwebview' && arg === 'name' && ++forwards === 1) continue;
    bad.push(receiver + '.callHandler(' + arg);
  }
  if (gate && forwards !== 1) bad.push('gate forwards ' + forwards + ' times');
  return bad;
}

export function verifyBridges(entries, { shim, side, nested, popup, sources }) {
  const names = (...routes) => new Set([...entries.keys()].filter(k => routes.includes(entries.get(k).route)));
  sameNames('bridge-shim', names('content', 'all', 'relay', 'local', 'modal'),
    matches(shim, /\bcase\s+['"](\w+)['"]\s*:/g));
  sameNames('side-panel', names('all', 'local'), matches(side, /\bname\s*===\s*['"](\w+)['"]/g));
  sameNames('nested-local', names('local', 'modal'), matches(nested, /(?<!typeof )\bmessage\.name\s*===\s*['"](\w+)['"]/g));
  // 旧插件的锁握手先于宿主业务能力，绝不能改由扩展代答。
  const calls = matches(popup, /\.callHandler\(\s*['"](\w+)['"]/g);
  if (!calls.delete('_fushiLockBridge')) throw new Error('Missing native handshake');
  for (const text of sources) {
    for (const name of matches(text, /\.callHandler\(\s*['"](\w+)['"]/g)) calls.add(name);
  }
  for (const name of calls) if (!entries.has(name)) throw new Error('Unregistered popup handler: ' + name);
  const ungated = [...ungatedCalls(popup, { gate: true }), ...sources.flatMap(text => ungatedCalls(text))];
  if (ungated.length) throw new Error('Popup bridge call bypasses __fushiPopupBridge: ' + ungated.join('; '));
}

export function buildExtensionManifest(entries) {
  const manifest = Object.fromEntries([...entries].filter(([, spec]) => spec.route !== 'none')
    .map(([name, spec]) => [name, spec.route]));
  return [
    '// Generated from popup_bridge_manifest.dart by sync-mirrors.mjs. Do not edit.',
    '(function (w) {',
    '  const routes = Object.freeze(' + JSON.stringify(manifest, null, 2).replace(/\n/g, '\n  ') + ');',
    '  const enabled = (...kinds) => Object.freeze(Object.fromEntries(Object.keys(routes)',
    '    .filter(key => kinds.includes(routes[key])).map(key => [key, true])));',
    '  w.__fushiPopupRoutes = Object.freeze({',
    "    content: enabled('content', 'all', 'local', 'relay', 'modal'),",
    "    side: enabled('all', 'local'),",
    "    nested: enabled('all', 'local', 'relay', 'modal'),",
    "    forward: enabled('all', 'relay'),",
    '  });',
    '})(window);', '',
  ].join('\n');
}

export function syncPopupBridges({ repo, checkOnly, actions }) {
  const ext = path.join(repo, 'tools/browser-extension');
  const read = (p, file) => fs.readFileSync(path.join(p, file), 'utf8');
  const assets = path.join(repo, 'fushi/assets/popup');
  const entries = readBridges(read(repo, 'fushi/lib/src/lookup/popup_bridge_manifest.dart'));
  verifyBridges(entries, {
    shim: read(ext, 'bridge-shim.js'), side: read(ext, 'side-panel.js'),
    nested: read(ext, 'nested-popup-host.js'), popup: read(assets, 'popup.js'),
    sources: [
      ...['dict-media.js', 'selection.js', 'global_lookup_host.js'].map(name => read(assets, name)),
      // 扩展分叉的 dict-media.js 不是字节镜像，单独查。
      read(ext, 'vendor/dict-media.js'),
    ],
  });
  const target = path.join(ext, 'popup-bridge.generated.js');
  const content = buildExtensionManifest(entries);
  if (fs.existsSync(target) && fs.readFileSync(target, 'utf8').replace(/\r\n/g, '\n') === content) return 0;
  actions.push((checkOnly ? '漂移' : '已生成') + ': popup-bridge.generated.js');
  if (!checkOnly) fs.writeFileSync(target, content);
  return 1;
}
