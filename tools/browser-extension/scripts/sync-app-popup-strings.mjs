#!/usr/bin/env node
// 扩展里 popup.js 目录 + 内容内搜索（window.i18nToc<名字>，i18n.js 的 POPUP_TOC_KEYS）与词条头按钮
// （window.__fushiHeaderLabels，i18n.js 的 POPUP_HEAD_KEYS）、已制卡面板（window.i18n<名字>，
// POPUP_MINED_KEYS）的文案从 app 的单一真相源 fushi/i18n_src/<域>/<语言>.json 派生，不在扩展里另翻一遍：
//   locales/en.js 里 BEGIN/END 标记之间的块、locales/<tag>.json 里这些键，都由本脚本写。
//
//   node scripts/sync-app-popup-strings.mjs          # 同步
//   node scripts/sync-app-popup-strings.mjs --check  # 只校验；有漂移 exit 1
//
// app 侧改了 / 新增了这些文案（i18n_sync.dart）后跑一次，再跑 sync-mirrors.mjs。新增名字时先在
// popup_settings_injection.dart 的 popupTocI18nJs() / popupHeadLabels() 与 i18n.js 的对应表各加一项
// （i18n.test.js 守卫两边逐项一致）。
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';

const HERE = path.dirname(url.fileURLToPath(import.meta.url));
const EXT = path.resolve(HERE, '..');
const LOCALES = path.join(EXT, 'locales');
const APP_I18N = path.resolve(EXT, '..', '..', 'fushi', 'i18n_src');
const BEGIN = '  // BEGIN app-popup-toc（scripts/sync-app-popup-strings.mjs 从 fushi/i18n_src/popup 生成，勿手改）';
const END = '  // END app-popup-toc';

export function popupKeys() {
  const src = fs.readFileSync(path.join(EXT, 'i18n.js'), 'utf8');
  return ['POPUP_TOC_KEYS', 'POPUP_HEAD_KEYS', 'POPUP_MINED_KEYS'].flatMap((table) => {
    const m = new RegExp('var ' + table + ' = \\{([\\s\\S]*?)\\};').exec(src);
    if (!m) throw new Error('i18n.js 里找不到 ' + table);
    return [...m[1].matchAll(/(\w+): '(\w+)'/g)].map((x) => ({ name: x[1], key: x[2] }));
  });
}

// app 的整份字典（全部域合并）。slang 的 `$count` 占位换成 popup.js 自己填的 `{count}`。
export function appPopupDict(tag) {
  const all = {};
  for (const domain of fs.readdirSync(APP_I18N)) {
    const file = path.join(APP_I18N, domain, tag + '.json');
    if (fs.existsSync(file)) Object.assign(all, JSON.parse(fs.readFileSync(file, 'utf8')));
  }
  return Object.fromEntries(Object.entries(all).map(([key, value]) =>
    [key, typeof value === 'string' ? value.replace(/\$(\w+)/g, '{$1}') : value]));
}

function renderEnBlock(keys, en) {
  const lines = keys.map(({ key }) => {
    if (typeof en[key] !== 'string') throw new Error('fushi/i18n_src 的 en 缺 ' + key);
    return '  ' + key + ': ' + JSON.stringify(en[key]) + ',';
  });
  return [BEGIN, ...lines, END].join('\n');
}

function syncEn(keys, out) {
  const file = path.join(LOCALES, 'en.js');
  const src = fs.readFileSync(file, 'utf8');
  const block = renderEnBlock(keys, appPopupDict('en'));
  let next;
  const b = src.indexOf(BEGIN);
  const e = src.indexOf(END);
  if (b >= 0 && e > b) {
    next = src.slice(0, b) + block + src.slice(e + END.length);
  } else {
    const close = src.lastIndexOf('};');
    next = src.slice(0, close) + block + '\n' + src.slice(close);
  }
  if (next !== src) out.push({ file, text: next });
}

function syncJson(keys, tag, out) {
  const file = path.join(LOCALES, tag + '.json');
  const src = fs.readFileSync(file, 'utf8');
  const dict = JSON.parse(src);
  const app = appPopupDict(tag);
  for (const { key } of keys) {
    if (typeof app[key] !== 'string') throw new Error('fushi/i18n_src 的 ' + tag + ' 缺 ' + key);
    dict[key] = app[key];
  }
  const next = JSON.stringify(dict, null, 2) + '\n';
  if (next !== src) out.push({ file, text: next });
}

function main() {
  const checkOnly = process.argv.includes('--check');
  const keys = popupKeys();
  const out = [];
  syncEn(keys, out);
  for (const f of fs.readdirSync(LOCALES).filter((n) => n.endsWith('.json')).sort()) {
    syncJson(keys, f.replace(/\.json$/, ''), out);
  }
  for (const { file, text } of out) {
    const rel = path.relative(EXT, file).replace(/\\/g, '/');
    if (checkOnly) console.log('drift: ' + rel);
    else { fs.writeFileSync(file, text); console.log('wrote ' + rel); }
  }
  if (checkOnly && out.length) {
    console.log('跑 node tools/browser-extension/scripts/sync-app-popup-strings.mjs 同步');
    process.exit(1);
  }
  if (!out.length) console.log('app popup strings in sync');
}

if (process.argv[1] && path.resolve(process.argv[1]) === url.fileURLToPath(import.meta.url)) main();
