#!/usr/bin/env node
/**
 * 零依赖查词弹窗脚本拼装器（#5574）。
 *
 * 把 `tools/popup/src/` 下的模块按清单顺序逐字节拼装回 `fushi/assets/popup/popup.js`：
 * - 无外部构建依赖（纯 Node.js ESM），保持所有平台 WebView 与浏览器扩展单文件加载零额外开销；
 * - 生成产物与镜像同步链路（`sync-mirrors.mjs --sync-popup`）无缝衔接；
 * - 支持 `--check`（仅校验是否与磁盘产物逐字节一致，供 CI / 守卫测试使用）。
 *
 * 用法：
 *   node tools/popup/build-popup.mjs                # 拼装写入 fushi/assets/popup/popup.js
 *   node tools/popup/build-popup.mjs --check        # 校验产物与源码拼装结果是否一致
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(__dirname, '..', '..');
export const SRC_DIR = path.join(__dirname, 'src');
export const OUTPUT_FILE = path.join(REPO_ROOT, 'fushi', 'assets', 'popup', 'popup.js');

/**
 * 模块拼装清单（顺序即执行顺序；后续拆分其他大段时只增清单项与 src 文件）。
 */
export const POPUP_MODULES = Object.freeze([
  '00-core.js',
  '90-toc-search.js',
]);

export function assemblePopupSource() {
  const parts = [];
  for (const name of POPUP_MODULES) {
    const filePath = path.join(SRC_DIR, name);
    if (!fs.existsSync(filePath)) {
      throw new Error(`Missing popup source module: ${path.relative(REPO_ROOT, filePath)}`);
    }
    parts.push(fs.readFileSync(filePath, 'utf8'));
  }
  return parts.join('');
}

export function checkPopupBundle() {
  const expected = assemblePopupSource();
  if (!fs.existsSync(OUTPUT_FILE)) {
    return { ok: false, reason: 'missing_output', expectedBytes: Buffer.byteLength(expected, 'utf8'), actualBytes: 0 };
  }
  const actual = fs.readFileSync(OUTPUT_FILE, 'utf8');
  return {
    ok: actual === expected,
    reason: actual === expected ? 'ok' : 'drift',
    expectedBytes: Buffer.byteLength(expected, 'utf8'),
    actualBytes: Buffer.byteLength(actual, 'utf8'),
  };
}

function main() {
  const args = new Set(process.argv.slice(2));
  const checkOnly = args.has('--check');

  if (checkOnly) {
    const result = checkPopupBundle();
    if (result.ok) {
      console.log(`popup.js 拼装一致 ✓ (${POPUP_MODULES.length} 个模块, ${result.actualBytes} bytes)`);
      return;
    }
    console.error(
      `popup.js 漂移（${result.reason}）：期望 ${result.expectedBytes} bytes，实际 ${result.actualBytes} bytes。` +
      '请运行 `node tools/popup/build-popup.mjs && node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup`。',
    );
    process.exit(1);
  }

  const assembled = assemblePopupSource();
  const prev = fs.existsSync(OUTPUT_FILE) ? fs.readFileSync(OUTPUT_FILE, 'utf8') : null;
  if (prev === assembled) {
    console.log(`popup.js 本已最新 ✓ (${POPUP_MODULES.length} 个模块, ${Buffer.byteLength(assembled, 'utf8')} bytes)`);
    return;
  }
  fs.writeFileSync(OUTPUT_FILE, assembled, 'utf8');
  console.log(`已拼装 popup.js (${POPUP_MODULES.length} 个模块, ${Buffer.byteLength(assembled, 'utf8')} bytes)`);
  console.log('提示：如修改了源码，请接着运行 `node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup` 同步扩展镜像。');
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main();
}
