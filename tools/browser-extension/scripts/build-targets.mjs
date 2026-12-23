#!/usr/bin/env node
// 单源码多浏览器打包脚本（#5555）：
// 从同一份 tools/browser-extension/ 源码生成 chrome / firefox / safari 三套扩展包，
// 不复制三份代码，且绝不改动源 manifest.json（Chrome 权限与行为保持原样）。
//
//   node tools/browser-extension/scripts/build-targets.mjs
//   node tools/browser-extension/scripts/build-targets.mjs --target firefox --out ./out
//
// 默认输出目录：<repo>/build/browser-extension/<target>（位于扩展目录与 Flutter asset 之外）。
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';

const HERE = path.dirname(url.fileURLToPath(import.meta.url));
const EXT_SRC = path.resolve(HERE, '..');
const REPO_ROOT = path.resolve(EXT_SRC, '..', '..');

export const TARGETS = ['chrome', 'firefox', 'safari'];

const FIREFOX_GECKO_ID = 'fushi-reader-bridge@fushi.app';
const FIREFOX_MIN_VERSION = '128.0'; // 支持 MV3 world: "MAIN" content scripts

const FIREFOX_REMOVED_PERMISSIONS = new Set(['tabCapture', 'offscreen', 'sidePanel']);
const SAFARI_REMOVED_PERMISSIONS = new Set(['tabCapture', 'offscreen', 'sidePanel', 'unlimitedStorage']);

function isExcluded(rel) {
  const top = rel.split(/[\\/]/)[0];
  return top === 'scripts' || top === 'dist' || /\.test\.js$/i.test(rel) || rel === 'README.md';
}

function walkFiles(dir, base = dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walkFiles(full, base, out);
    } else {
      out.push(path.relative(base, full).replace(/\\/g, '/'));
    }
  }
  return out;
}

/**
 * 从 background.js 的顶部 importScripts(...) 提取依赖脚本列表（单一真相源）。
 * Firefox / Safari 使用 MV3 background.scripts（event page），不存在 Worker 的 importScripts。
 */
export function extractBackgroundScripts(backgroundSource) {
  const match = /\bimportScripts\s*\(([^)]*)\)/.exec(backgroundSource);
  if (!match) {
    throw new Error('Could not locate importScripts(...) in background.js');
  }
  const scripts = [];
  const strRe = /['"]([^'"]+)['"]/g;
  let m;
  while ((m = strRe.exec(match[1])) !== null) {
    scripts.push(m[1]);
  }
  if (scripts.length === 0) {
    throw new Error('importScripts(...) in background.js contained no script literals');
  }
  return [...scripts, 'background.js'];
}

function deepClone(obj) {
  return JSON.parse(JSON.stringify(obj));
}

function stripSandboxConfig(manifest) {
  delete manifest.sandbox;
  if (manifest.content_security_policy && typeof manifest.content_security_policy === 'object') {
    delete manifest.content_security_policy.sandbox;
  }
}

/**
 * 按目标浏览器转换 manifest.json（纯函数，不修改输入）。
 */
export function transformManifest(sourceManifest, target, backgroundScripts) {
  if (!TARGETS.includes(target)) {
    throw new Error(`Unknown target: ${target} (expected one of: ${TARGETS.join(', ')})`);
  }
  const m = deepClone(sourceManifest);
  if (target === 'chrome') {
    return m;
  }
  if (!Array.isArray(backgroundScripts) || backgroundScripts.length === 0) {
    throw new Error(`Target ${target} requires non-empty backgroundScripts`);
  }

  if (target === 'firefox') {
    m.permissions = (m.permissions || []).filter((p) => !FIREFOX_REMOVED_PERMISSIONS.has(p));
    m.background = { scripts: [...backgroundScripts] };
    if (m.side_panel && m.side_panel.default_path) {
      m.sidebar_action = {
        default_panel: m.side_panel.default_path,
        default_title: m.name,
        ...(m.action && m.action.default_icon ? { default_icon: m.action.default_icon } : {}),
      };
      delete m.side_panel;
    }
    stripSandboxConfig(m);
    m.browser_specific_settings = {
      ...(m.browser_specific_settings || {}),
      gecko: {
        id: FIREFOX_GECKO_ID,
        strict_min_version: FIREFOX_MIN_VERSION,
      },
    };
    return m;
  }

  // safari
  m.permissions = (m.permissions || []).filter((p) => !SAFARI_REMOVED_PERMISSIONS.has(p));
  m.background = { scripts: [...backgroundScripts], persistent: false };
  delete m.side_panel;
  stripSandboxConfig(m);
  if (Array.isArray(m.content_scripts)) {
    for (const cs of m.content_scripts) {
      // 旧版 Safari Web Extensions 不支持 match_origin_as_fallback。
      delete cs.match_origin_as_fallback;
    }
  }
  return m;
}

/**
 * 构建单个目标目录并返回打包文件数与 manifest。
 */
export function buildTarget({ target, srcDir = EXT_SRC, outRoot }) {
  if (!TARGETS.includes(target)) {
    throw new Error(`Unknown target: ${target}`);
  }
  const outDir = path.join(outRoot, target);
  fs.rmSync(outDir, { recursive: true, force: true });
  fs.mkdirSync(outDir, { recursive: true });

  const bgSource = fs.readFileSync(path.join(srcDir, 'background.js'), 'utf8');
  const bgScripts = target === 'chrome' ? null : extractBackgroundScripts(bgSource);
  const srcManifestText = fs.readFileSync(path.join(srcDir, 'manifest.json'), 'utf8');
  const srcManifest = JSON.parse(srcManifestText);
  const outManifest = transformManifest(srcManifest, target, bgScripts);

  const files = walkFiles(srcDir).filter((rel) => !isExcluded(rel));
  for (const rel of files) {
    const dest = path.join(outDir, rel);
    fs.mkdirSync(path.dirname(dest), { recursive: true });
    if (rel === 'manifest.json') {
      if (target === 'chrome') {
        fs.copyFileSync(path.join(srcDir, rel), dest);
      } else {
        fs.writeFileSync(dest, JSON.stringify(outManifest, null, 2) + '\n', 'utf8');
      }
    } else {
      fs.copyFileSync(path.join(srcDir, rel), dest);
    }
  }

  return { target, outDir, fileCount: files.length, manifest: outManifest };
}

function parseArgs(argv) {
  let target = 'all';
  let outRoot = path.join(REPO_ROOT, 'build', 'browser-extension');
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--target' && i + 1 < argv.length) {
      target = argv[++i];
    } else if (arg.startsWith('--target=')) {
      target = arg.slice('--target='.length);
    } else if (arg === '--out' && i + 1 < argv.length) {
      outRoot = path.resolve(argv[++i]);
    } else if (arg.startsWith('--out=')) {
      outRoot = path.resolve(arg.slice('--out='.length));
    } else if (arg === '--help' || arg === '-h') {
      console.log('Usage: node scripts/build-targets.mjs [--target chrome|firefox|safari|all] [--out <dir>]');
      process.exit(0);
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  const targets = target === 'all' ? TARGETS : [target];
  for (const t of targets) {
    if (!TARGETS.includes(t)) {
      throw new Error(`Unknown target: ${t} (expected chrome, firefox, safari, or all)`);
    }
  }
  return { targets, outRoot };
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === url.fileURLToPath(import.meta.url);
if (isMain) {
  const { targets, outRoot } = parseArgs(process.argv.slice(2));
  for (const target of targets) {
    const result = buildTarget({ target, outRoot });
    console.log(`[build-targets] ${target}: ${result.fileCount} files -> ${result.outDir}`);
    if (target === 'safari') {
      console.log(`[build-targets] safari next step: xcrun safari-web-extension-converter "${result.outDir}"`);
      console.log('[build-targets] safari note: verify content_scripts world:"MAIN" on your target Safari version.');
    }
  }
}
