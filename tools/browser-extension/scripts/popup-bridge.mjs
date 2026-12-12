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
  const rest = body.replace(/(\w+)\(\s*'(\w+)',\s*PopupBridgeGroup\.(\w+),\s*'([^']+)',\s*'([^']+)',\s*PopupExtensionRoute\.(none|all|local|content|relay|modal),?\s*\)/g,
    (_, id, name, group, args, result, route) => {
      if (rows.has(name) || id !== name || name === '_fushiLockBridge') {
        throw new Error('Duplicate, reserved or mismatched bridge name ' + name);
      }
      rows.set(name, { group, args, result, route });
      return '';
    });
  if (!rows.size || rest.replace(/[,\s]/g, '')) throw new Error('Unparsed PopupBridge rows: ' + rest.slice(0, 160));
  return rows;
}

function matches(text, pattern) {
  return new Set(Array.from(text.matchAll(pattern), m => m[1]));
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
    sources: ['dict-media.js', 'selection.js', 'global_lookup_host.js'].map(name => read(assets, name)),
  });
  const target = path.join(ext, 'popup-bridge.generated.js');
  const content = buildExtensionManifest(entries);
  if (fs.existsSync(target) && fs.readFileSync(target, 'utf8').replace(/\r\n/g, '\n') === content) return 0;
  actions.push((checkOnly ? '漂移' : '已生成') + ': popup-bridge.generated.js');
  if (!checkOnly) fs.writeFileSync(target, content);
  return 1;
}
