#!/usr/bin/env node
/**
 * 首次弹窗 JS 解析/编译耗时基准（#5574）。
 *
 * 对比：
 *   1. 单文件拼装产物（`fushi/assets/popup/popup.js`，一次 `vm.compileFunction` 编译）
 *   2. 多文件按序加载（逐模块 `vm.compileFunction` 编译）
 *
 * 用法：
 *   node tools/popup/bench-popup.mjs [iterations=30]
 */
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { performance } from 'node:perf_hooks';
import { OUTPUT_FILE, POPUP_MODULES, SRC_DIR } from './build-popup.mjs';

const iterations = Math.max(5, Number(process.argv[2]) || 30);

const bundleSource = fs.readFileSync(OUTPUT_FILE, 'utf8');
const moduleSources = POPUP_MODULES.map((name) => ({
  name,
  source: fs.readFileSync(path.join(SRC_DIR, name), 'utf8'),
}));

function measureCompile(fn) {
  // Warmup
  for (let i = 0; i < 3; i++) fn(i);
  const samples = [];
  for (let i = 0; i < iterations; i++) {
    const t0 = performance.now();
    fn(i);
    samples.push(performance.now() - t0);
  }
  samples.sort((a, b) => a - b);
  const mean = samples.reduce((a, b) => a + b, 0) / samples.length;
  const p50 = samples[Math.floor(samples.length * 0.5)];
  const p90 = samples[Math.floor(samples.length * 0.9)];
  return { mean, p50, p90 };
}

let compiledCount = 0;

const single = measureCompile((i) => {
  const fn = vm.compileFunction(bundleSource, [], { filename: `popup.bundle.${i}.js` });
  if (typeof fn === 'function') compiledCount += 1;
});

const multi = measureCompile((i) => {
  for (const mod of moduleSources) {
    const fn = vm.compileFunction(mod.source, [], { filename: `${mod.name}.${i}.js` });
    if (typeof fn === 'function') compiledCount += 1;
  }
});

const fmt = (n) => `${n.toFixed(2)}ms`;
console.log(`Popup JS V8 compile benchmark (iterations=${iterations}, modules=${POPUP_MODULES.length}, total=${Buffer.byteLength(bundleSource, 'utf8')} bytes):`);
console.log(`  assembled single-file : p50=${fmt(single.p50)} p90=${fmt(single.p90)} mean=${fmt(single.mean)}`);
console.log(`  multi-file sequential : p50=${fmt(multi.p50)} p90=${fmt(multi.p90)} mean=${fmt(multi.mean)}`);
console.log(`  delta (single - multi): p50=${fmt(single.p50 - multi.p50)} mean=${fmt(single.mean - multi.mean)} (compiled=${compiledCount})`);
