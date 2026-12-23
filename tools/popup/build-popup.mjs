#!/usr/bin/env node
// 查词弹窗 popup.js 零依赖源码拼接脚本（#5574 方案 A）：
//   真源在 tools/popup/src/（按显式顺序分模块维护）；
//   产物为 fushi/assets/popup/popup.js（单文件零冷启动性能回归，兼容现有 3 份镜像与全部 Dart/JS 守卫）。
//
// 用法：
//   node tools/popup/build-popup.mjs          # 重新拼接写入 fushi/assets/popup/popup.js
//   node tools/popup/build-popup.mjs --check  # 只校验不写盘；有漂移 exit 1（可挂 CI/pre-commit）
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';

const HERE = path.dirname(url.fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '..', '..');
const SRC_DIR = path.join(HERE, 'src');
const OUT_FILE = path.join(REPO, 'fushi', 'assets', 'popup', 'popup.js');

export const POPUP_PARTS = [
  '00-core.js',
  '90-toc-search.js',
];

export function assemblePopupBytes() {
  const chunks = POPUP_PARTS.map((name) => {
    const file = path.join(SRC_DIR, name);
    if (!fs.existsSync(file)) {
      throw new Error(`缺少 popup 源码分片: ${path.relative(REPO, file)}`);
    }
    return fs.readFileSync(file);
  });
  return Buffer.concat(chunks);
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === url.fileURLToPath(import.meta.url);
if (isMain) {
  const checkOnly = process.argv.includes('--check');
  const want = assemblePopupBytes();
  const have = fs.existsSync(OUT_FILE) ? fs.readFileSync(OUT_FILE) : null;
  if (have && have.equals(want)) {
    console.log(checkOnly ? 'popup.js 与 tools/popup/src/ 一致 ✓' : 'popup.js 本已最新 ✓');
    process.exit(0);
  }
  if (checkOnly) {
    console.error('漂移: fushi/assets/popup/popup.js ≠ tools/popup/src/ 拼接产物（请运行 node tools/popup/build-popup.mjs）');
    process.exit(1);
  }
  fs.writeFileSync(OUT_FILE, want);
  console.log(`已拼接 ${POPUP_PARTS.length} 个源码模块 → fushi/assets/popup/popup.js (${want.length} B)`);
}
