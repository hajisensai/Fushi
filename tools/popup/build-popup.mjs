#!/usr/bin/env node
/**
 * 零依赖查词弹窗脚本拼装器（#5574）。
 *
 * 真源是 `tools/popup/src/*.js`，`fushi/assets/popup/popup.js` 是它们按文件名顺序逐字节拼出来的
 * 产物：所有平台的 WebView 与浏览器扩展仍只加载一个文件，也不引入任何打包依赖。
 * 模块清单就是目录本身（`NN-名字.js`，数字定顺序），不另写一份名单。
 *
 * 用法（说明与在途改动的迁移步骤见 tools/popup/README.md）：
 *   node tools/popup/build-popup.mjs           # src → popup.js
 *   node tools/popup/build-popup.mjs --check   # 只校验，漂移 exit 1
 *   node tools/popup/build-popup.mjs --split   # popup.js → src（只给拆分前开出的分支迁移用）
 *
 * 写盘前会看 git 状态，会盖掉另一侧还没搬过去的改动时拒绝执行；确认要丢弃时加 `--force`。
 */
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = path.resolve(__dirname, '..', '..');
export const SRC_DIR = path.join(__dirname, 'src');
export const OUTPUT_FILE = path.join(REPO_ROOT, 'fushi', 'assets', 'popup', 'popup.js');

const SRC_REL = 'tools/popup/src';
const OUTPUT_REL = 'fushi/assets/popup/popup.js';
const MODULE_NAME = /^\d\d-[a-z0-9-]+\.js$/;

/** 校验并排序模块文件名；不合命名规则的文件直接报错，免得它留在 src 里却没被拼进去。 */
export function orderPopupModules(names) {
  const bad = names.filter((name) => !MODULE_NAME.test(name));
  if (bad.length > 0) {
    throw new Error(`${SRC_REL} 里有不合命名规则 NN-名字.js 的文件: ${bad.join(', ')}`);
  }
  if (names.length === 0) throw new Error(`${SRC_REL} 里没有模块`);
  return [...names].sort();
}

/** 当前的模块：[{ name, source: Buffer }]，顺序即拼装顺序。 */
export function readPopupModules() {
  return orderPopupModules(fs.readdirSync(SRC_DIR)).map((name) => ({
    name,
    source: fs.readFileSync(path.join(SRC_DIR, name)),
  }));
}

export function assemblePopupSource() {
  return Buffer.concat(readPopupModules().map((mod) => mod.source));
}

export function checkPopupBundle() {
  const expected = assemblePopupSource();
  const actual = fs.existsSync(OUTPUT_FILE) ? fs.readFileSync(OUTPUT_FILE) : null;
  const ok = actual !== null && actual.equals(expected);
  return {
    ok,
    reason: ok ? 'ok' : actual === null ? 'missing_output' : 'drift',
    expectedBytes: expected.length,
    actualBytes: actual === null ? 0 : actual.length,
  };
}

function lineStartOffsets(text, needle) {
  const found = [];
  for (let at = text.indexOf(needle); at >= 0; at = text.indexOf(needle, at + 1)) {
    if (at === 0 || text[at - 1] === '\n') found.push(at);
  }
  return found;
}

/** 模块开头的若干整行，取到在整份拼装结果里唯一为止：拆分时靠它认出模块从哪里开始。 */
function moduleAnchor(name, source, assembled) {
  let end = 0;
  while ((end = source.indexOf('\n', end) + 1) > 0) {
    const head = source.slice(0, end);
    if (lineStartOffsets(assembled, head).length === 1) return head;
  }
  throw new Error(`${name} 的开头在拼装结果里不唯一，认不出模块边界`);
}

/**
 * 把一份改过的 popup.js 按 [modules]（`{name, source: string}`）的边界切回各模块。
 * 边界是第二个模块起每个模块的开头几行；这几行本身被改掉 / 重复时报错，不猜。
 */
export function splitPopupSource(popup, modules) {
  if (/^(<{7}|>{7})( |$)/m.test(popup)) {
    throw new Error('popup.js 里还有没解完的合并冲突标记');
  }
  const assembled = modules.map((mod) => mod.source).join('');
  const starts = [0];
  for (const { name, source } of modules.slice(1)) {
    const at = lineStartOffsets(popup, moduleAnchor(name, source, assembled));
    if (at.length !== 1 || at[0] <= starts.at(-1)) {
      throw new Error(
        `在 popup.js 里定位不到 ${name} 的开头（找到 ${at.length} 处）：` +
        '它开头的几行被改过、重复或挪了位置，请先还原这几行，拆完再到 src 里改',
      );
    }
    starts.push(at[0]);
  }
  return modules.map(({ name }, i) => ({ name, source: popup.slice(starts[i], starts[i + 1]) }));
}

/**
 * src → popup.js 会不会盖掉只写在 popup.js 里的改动；会就返回原因，否则 null。
 * `headConsistent`：HEAD 里的 src 拼起来等于 HEAD 里的 popup.js（没有 src 时为 false）。
 */
export function buildBlocker({ headConsistent, bundleDirty, srcDirty }) {
  if (!headConsistent) return '当前提交里 popup.js 与 src 就不一致（分支上有直接改 popup.js 的提交）';
  if (bundleDirty && !srcDirty) return 'popup.js 有未提交的改动，而 src 没有改过';
  return null;
}

/** popup.js → src 会不会盖掉只写在 src 里的改动；会就返回原因，否则 null。 */
export function splitBlocker({ headConsistent, bundleDirty, srcDirty, srcUnstaged }) {
  if (srcUnstaged) return 'src 有未暂存的改动';
  if (headConsistent && srcDirty && !bundleDirty) return 'src 有改动，而 popup.js 没有改过';
  return null;
}

function git(...args) {
  return execFileSync('git', args, {
    cwd: REPO_ROOT,
    maxBuffer: 64 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
}

function gitState() {
  const names = git('ls-tree', '--name-only', 'HEAD', `${SRC_REL}/`).toString('utf8').split('\n').filter(Boolean).sort();
  const head = Buffer.concat(names.map((name) => git('show', `HEAD:${name}`)));
  const status = (rel) => git('status', '--porcelain', '--untracked-files=all', '--', rel)
    .toString('utf8').split('\n').filter(Boolean);
  const src = status(SRC_REL);
  return {
    headConsistent: names.length > 0 && head.equals(git('show', `HEAD:${OUTPUT_REL}`)),
    bundleDirty: status(OUTPUT_REL).length > 0,
    srcDirty: src.length > 0,
    srcUnstaged: src.some((line) => line[1] !== ' '),
  };
}

/** src → popup.js。返回有没有写盘；会丢改动时抛错。 */
export function buildPopup({ force = false } = {}) {
  if (checkPopupBundle().ok) return false;
  const blocked = force ? null : buildBlocker(gitState());
  if (blocked) {
    throw new Error(
      `没有拼装：${blocked}，拼装会把 popup.js 里的改动盖掉。\n` +
      '先把它们搬回 src：node tools/popup/build-popup.mjs --split\n' +
      '确认不要 popup.js 里的改动：node tools/popup/build-popup.mjs --force',
    );
  }
  fs.writeFileSync(OUTPUT_FILE, assemblePopupSource());
  return true;
}

/** popup.js → src。返回改动了的模块名；会丢改动时抛错。 */
export function splitPopup({ force = false } = {}) {
  if (checkPopupBundle().ok) return [];
  const blocked = force ? null : splitBlocker(gitState());
  if (blocked) {
    throw new Error(
      `没有拆分：${blocked}，拆分会把 src 里的改动盖掉。\n` +
      '以 src 为准：node tools/popup/build-popup.mjs\n' +
      '以 popup.js 为准：先 git add tools/popup/src 或提交，仍被拒时加 --force',
    );
  }
  const modules = readPopupModules().map(({ name, source }) => ({ name, source: source.toString('utf8') }));
  const next = splitPopupSource(fs.readFileSync(OUTPUT_FILE, 'utf8'), modules);
  const changed = next.filter((mod, i) => mod.source !== modules[i].source);
  for (const { name, source } of changed) fs.writeFileSync(path.join(SRC_DIR, name), source);
  return changed.map((mod) => mod.name);
}

const SYNC_HINT = '接着运行 `node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup` 同步扩展镜像。';

function main() {
  const args = new Set(process.argv.slice(2));
  const unknown = [...args].filter((arg) => !['--check', '--split', '--force'].includes(arg));
  if (unknown.length > 0) throw new Error(`不认识的参数: ${unknown.join(' ')}`);
  const force = args.has('--force');

  if (args.has('--check')) {
    const result = checkPopupBundle();
    if (!result.ok) {
      throw new Error(
        `popup.js 漂移（${result.reason}）：src 拼出 ${result.expectedBytes} bytes，popup.js 是 ${result.actualBytes} bytes。` +
        '改了 src 就重新拼装，直接改了 popup.js 就 --split，见 tools/popup/README.md。',
      );
    }
    console.log(`popup.js 与 src 一致（${result.actualBytes} bytes）`);
  } else if (args.has('--split')) {
    const changed = splitPopup({ force });
    console.log(changed.length > 0 ? `已搬回 src: ${changed.join(', ')}。${SYNC_HINT}` : 'popup.js 与 src 本已一致');
  } else {
    console.log(buildPopup({ force }) ? `已拼装 popup.js。${SYNC_HINT}` : 'popup.js 本已最新');
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    main();
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
