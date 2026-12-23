import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';
import vm from 'node:vm';
import { assemblePopupBytes, POPUP_PARTS } from './build-popup.mjs';

const HERE = path.dirname(url.fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '..', '..');
const SRC_DIR = path.join(HERE, 'src');
const POPUP_OUT = path.join(REPO, 'fushi', 'assets', 'popup', 'popup.js');
const VENDOR_EXT = path.join(REPO, 'tools', 'browser-extension', 'vendor', 'popup.js');
const VENDOR_APP = path.join(REPO, 'fushi', 'assets', 'browser_extension', 'vendor', 'popup.js');

test('tools/popup/src 拼接产物与三份 popup.js 镜像字节完全一致', () => {
  const assembled = assemblePopupBytes();
  assert.ok(assembled.equals(fs.readFileSync(POPUP_OUT)), 'assets/popup/popup.js 漂移');
  assert.ok(assembled.equals(fs.readFileSync(VENDOR_EXT)), 'tools/browser-extension/vendor/popup.js 漂移');
  assert.ok(assembled.equals(fs.readFileSync(VENDOR_APP)), 'fushi/assets/browser_extension/vendor/popup.js 漂移');
});

test('拼接后的 popup.js 可被 V8 正常编译（无语法错误）', () => {
  const code = assemblePopupBytes().toString('utf8');
  assert.doesNotThrow(() => new vm.Script(code, { filename: 'popup.js' }));
});

test('90-toc-search.js 封装目录与内容内搜索并满足主文件调用的 4 个跨模块符号契约', () => {
  assert.deepEqual(POPUP_PARTS, ['00-core.js', '90-toc-search.js']);
  const core = fs.readFileSync(path.join(SRC_DIR, '00-core.js'), 'utf8');
  const toc = fs.readFileSync(path.join(SRC_DIR, '90-toc-search.js'), 'utf8');

  const contractSymbols = [
    '__fushiFind',
    '__fushiTocReset',
    '__fushiTocSchedule',
    'buildTocButton',
  ];
  for (const sym of contractSymbols) {
    assert.ok(core.includes(sym), `00-core.js 应引用契约符号 ${sym}`);
    assert.ok(
      new RegExp(`(?:function|const|let|var)\\s+${sym}\\b`).test(toc),
      `90-toc-search.js 应定义契约符号 ${sym}`,
    );
  }
});
