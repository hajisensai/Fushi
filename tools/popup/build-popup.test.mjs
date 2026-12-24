import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {
  OUTPUT_FILE,
  POPUP_MODULES,
  SRC_DIR,
  assemblePopupSource,
  checkPopupBundle,
} from './build-popup.mjs';

test('tools/popup/src modules assemble byte-identically to fushi/assets/popup/popup.js', () => {
  const result = checkPopupBundle();
  assert.equal(result.ok, true, `popup.js drifted: ${JSON.stringify(result)}`);
  assert.equal(result.actualBytes, result.expectedBytes);
});

test('90-toc-search.js owns the TOC and in-content search subsystem cleanly', () => {
  const core = fs.readFileSync(path.join(SRC_DIR, '00-core.js'), 'utf8');
  const toc = fs.readFileSync(path.join(SRC_DIR, '90-toc-search.js'), 'utf8');

  assert.ok(toc.startsWith('// 查词弹窗目录 + 内容内搜索'), '90-toc-search.js must start at the TOC section header');
  assert.ok(toc.includes('function __fushiFindOpen('), '90-toc-search.js must contain in-content search');
  assert.ok(toc.includes('window.fushiPopupOpenFind'), '90-toc-search.js must expose fushiPopupOpenFind');
  assert.ok(toc.includes('window.__fushiTocDebug'), '90-toc-search.js must expose __fushiTocDebug');
  assert.ok(!core.includes('function __fushiFindOpen('), '00-core.js must not duplicate in-content search');
});

test('every listed module exists and contains no bare Unicode non-characters', () => {
  const nonChar = /[\uFDD0-\uFDEF\uFFFE\uFFFF]/;
  for (const name of POPUP_MODULES) {
    const content = fs.readFileSync(path.join(SRC_DIR, name), 'utf8');
    assert.ok(content.length > 0, `${name} should not be empty`);
    assert.equal(nonChar.test(content), false, `${name} must not contain raw Unicode non-characters`);
  }
  assert.equal(assemblePopupSource(), fs.readFileSync(OUTPUT_FILE, 'utf8'));
});
