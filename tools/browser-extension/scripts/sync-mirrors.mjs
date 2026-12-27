#!/usr/bin/env node
// 扩展镜像一键同步：tools/browser-extension（真源）→ fushi/assets/browser_extension（Flutter
// asset 打包镜像）。此前同步靠「手动 cp + Dart 字节守卫兜底」，漏拷任一文件守卫即红且提示晦涩；
// 现在改动扩展后跑一次本脚本即可，守卫只做最后防线。
//
//   node scripts/sync-mirrors.mjs               # 同步（新增/更新/删除多余文件）
//   node scripts/sync-mirrors.mjs --sync-popup  # 先从 tools/popup/src 拼出 popup.js，把 fushi/assets/popup/ 四件套同步到 vendor/，再同步镜像
//   node scripts/sync-mirrors.mjs --check       # 只校验不写盘；有漂移 exit 1（可挂 CI/pre-commit）
//
// 排除项（不进 app bundle）：*.test.js、scripts/、README.md。
// 另外校验 vendor/ 四件套（popup.js/popup.css/popup.html/selection.js）与其上游
// fushi/assets/popup/ 是否字节一致——它们的真源在 app 侧，方向是 assets/popup → 两处 vendor/，
// 默认**绝不**反向覆盖，只报告漂移；显式传 --sync-popup 时才按单向真源方向从 assets/popup/
// 同步到 tools/browser-extension/vendor/，随后一并更新 fushi/assets/browser_extension/vendor/。
// 其中 popup.js 自己又是 tools/popup/src/ 拼出来的（tools/popup/README.md），--check 一并校验。
// vendor/dict-media.js 允许有扩展侧分叉（image:// → http 重写），不在校验列表。
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';
import { buildPopup, checkPopupBundle } from '../../popup/build-popup.mjs';
import { syncPopupBridges } from './popup-bridge.mjs';
import { syncPopupDisplaySettings } from './popup-display-settings.mjs';

const HERE = path.dirname(url.fileURLToPath(import.meta.url));
const SRC = path.resolve(HERE, '..'); // tools/browser-extension
const REPO = path.resolve(SRC, '..', '..'); // 仓库根
const DEST = path.join(REPO, 'fushi', 'assets', 'browser_extension');
const POPUP_UPSTREAM = path.join(REPO, 'fushi', 'assets', 'popup');
const VENDOR_FROM_POPUP = ['popup.js', 'popup.css', 'popup.html', 'selection.js'];

const checkOnly = process.argv.includes('--check');
const syncPopup = process.argv.includes('--sync-popup');

function excluded(rel) {
  const top = rel.split(/[\\/]/)[0];
  return top === 'scripts' || /\.test\.js$/i.test(rel) || rel === 'README.md';
}

function walk(dir, base, out) {
  base = base || dir;
  out = out || [];
  if (!fs.existsSync(dir)) return out;
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, base, out);
    else out.push(path.relative(base, p).replace(/\\/g, '/'));
  }
  return out;
}

function sameBytes(a, b) {
  if (!fs.existsSync(a) || !fs.existsSync(b)) return false;
  const ba = fs.readFileSync(a);
  const bb = fs.readFileSync(b);
  return ba.equals(bb);
}

let drift = 0;
const actions = [];

// 可选：显式传 --sync-popup 且非 --check 时，先按真源方向将 assets/popup/ 四件套同步到 vendor/。
if (syncPopup && !checkOnly) {
  // popup.js 里有还没搬回 src 的改动时拒绝拼装：把原因和下一步原样打出来，什么都不写。
  let assembled = false;
  try {
    assembled = buildPopup();
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
  if (assembled) {
    drift++;
    actions.push('已从 tools/popup/src 拼装: fushi/assets/popup/popup.js');
  }
  for (const name of VENDOR_FROM_POPUP) {
    const upstream = path.join(POPUP_UPSTREAM, name);
    const vendor = path.join(SRC, 'vendor', name);
    if (!fs.existsSync(upstream)) {
      throw new Error(`缺少上游文件: ${path.relative(REPO, upstream)}`);
    }
    if (sameBytes(upstream, vendor)) continue;
    fs.mkdirSync(path.dirname(vendor), { recursive: true });
    fs.copyFileSync(upstream, vendor);
    drift++;
    actions.push(`已从 assets/popup 同步: vendor/${name}`);
  }
}

// 先生成扩展解码表，再把成品同步到 Flutter 镜像。
drift += syncPopupBridges({ repo: REPO, checkOnly, actions });
drift += syncPopupDisplaySettings({ repo: REPO, checkOnly, actions });

// ── 真源 → assets 镜像 ──
const srcFiles = walk(SRC).filter((rel) => !excluded(rel));
const destFiles = walk(DEST);

for (const rel of srcFiles) {
  const from = path.join(SRC, rel);
  const to = path.join(DEST, rel);
  if (sameBytes(from, to)) continue;
  drift++;
  if (checkOnly) {
    actions.push(`漂移: ${rel}`);
  } else {
    fs.mkdirSync(path.dirname(to), { recursive: true });
    fs.copyFileSync(from, to);
    actions.push(`已同步: ${rel}`);
  }
}
for (const rel of destFiles) {
  if (srcFiles.includes(rel)) continue;
  drift++;
  if (checkOnly) {
    actions.push(`镜像多余文件: ${rel}`);
  } else {
    fs.rmSync(path.join(DEST, rel));
    actions.push(`已删除镜像多余文件: ${rel}`);
  }
}

// ── vendor 四件套 ↔ assets/popup 上游校验（只报告，不写盘）──
let vendorDrift = 0;
if (!checkPopupBundle().ok) {
  vendorDrift++;
  actions.push('popup.js 漂移: fushi/assets/popup/popup.js ≠ tools/popup/src 拼装结果（见 tools/popup/README.md）');
}
for (const name of VENDOR_FROM_POPUP) {
  const upstream = path.join(POPUP_UPSTREAM, name);
  const vendor = path.join(SRC, 'vendor', name);
  if (!sameBytes(upstream, vendor)) {
    vendorDrift++;
    actions.push(
      `vendor 漂移: vendor/${name} ≠ fushi/assets/popup/${name}` +
      `（上游在 assets/popup，可执行: node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup）`);
  }
}

// ── 设计系统共享库 → fushi_server WebUI（packages/fushi_server/lib/src/admin/web_kit.g.dart）──
// 服务端 WebUI 用同一套 M3E 设计系统（token / 配色算法 / 主题决议 / 控件形态 / 下拉 / 图标），
// `dart build cli` 出的单个可执行文件不带资源目录，所以把这些文件原样内嵌成 Dart 字符串，
// 由 admin_server 以 /kit/<文件名> 提供。真源仍是本目录；改了这里跑本脚本即重生成。
const WEB_KIT_FILES = [
  'theme.css',
  'material.css',
  'material-color.js',
  'theme-palette.js',
  'theme.js',
  'icons.js',
  'glass-select.js',
  'mining-draft.js',
];
const WEB_KIT_DART = path.join(REPO, 'packages', 'fushi_server', 'lib', 'src', 'admin', 'web_kit.g.dart');

function dartString(text) {
  // JSON 字符串字面量是合法的 Dart 双引号字符串，只差 `$` 插值要转义。
  return JSON.stringify(text).replace(/\$/g, '\\$');
}

function renderWebKit() {
  const entries = WEB_KIT_FILES.map((name) => {
    const text = fs.readFileSync(path.join(SRC, name), 'utf8');
    return `  '${name}': ${dartString(text)},`;
  });
  return [
    '// GENERATED by tools/browser-extension/scripts/sync-mirrors.mjs — 勿手改。',
    '// 真源在 tools/browser-extension/；改完那边跑 `node tools/browser-extension/scripts/sync-mirrors.mjs`。',
    '// 守卫：packages/fushi_server/test/web_kit_sync_test.dart。',
    '// dart format off',
    '// ignore_for_file: lines_longer_than_80_chars, prefer_single_quotes',
    'library;',
    '',
    '/// 设计系统共享库文件（键 = /kit/ 下的文件名，值 = 文件内容）。',
    'const Map<String, String> kWebKitFiles = <String, String>{',
    ...entries,
    '};',
    '',
  ].join('\n');
}

{
  const want = renderWebKit();
  const have = fs.existsSync(WEB_KIT_DART) ? fs.readFileSync(WEB_KIT_DART, 'utf8') : null;
  if (have !== want) {
    drift++;
    if (checkOnly) {
      actions.push('漂移: packages/fushi_server/lib/src/admin/web_kit.g.dart');
    } else {
      fs.writeFileSync(WEB_KIT_DART, want);
      actions.push('已重生成: packages/fushi_server/lib/src/admin/web_kit.g.dart');
    }
  }
}

for (const line of actions) console.log(line);
if (checkOnly) {
  if (drift + vendorDrift === 0) {
    console.log('镜像一致 ✓');
  } else {
    console.error(`共 ${drift + vendorDrift} 处漂移（--check 模式未写盘）`);
    process.exit(1);
  }
} else {
  console.log(drift === 0 ? '镜像本已一致 ✓' : `已同步 ${drift} 个文件 → fushi/assets/browser_extension`);
  if (vendorDrift > 0) {
    console.error(`注意：${vendorDrift} 处 popup 产物与上游不一致（见上，需手动处理）`);
    process.exit(1);
  }
}
