#!/usr/bin/env node
// SRS 捐赠内容密文：把服务端全部 `<donorId>.content.age`（age 密文：卡片的词 + 查词事件）连同它对齐的 `<donorId>.revlog` 与
// （有的话）`<donorId>.extras.json.gz` 增量拉到本机数据目录
// （src/srs_donations.js「管理」；设计 docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）。只落密文，解密私钥不在这里。
//
//   ADMIN_USER=… ADMIN_PASS=… node scripts/srs_content_pull.mjs [--out <目录>] [--base https://rank.fushi.moe]
//
//   --out：本机数据目录，默认 D:\fushi-train\data\donations（环境变量 FUSHI_DONATIONS_DIR 可改默认）。
//   --base：服务地址，默认环境变量 LEADERBOARD_URL，再默认 https://rank.fushi.moe。
//
// 版本文件（训练端 tool/rwkv_train 拿它们核对三样文件是不是同一版）：`<donorId>.revlog.meta.json` = {updatedAt}（.revlog 的版本），
// `<donorId>.content.meta.json` = {updatedAt, revlogUpdatedAt}（内容密文的版本与它对齐的 .revlog 版本）。附加文件随 .revlog：
// .revlog 换了或服务端已没有附加文件时，本地旧附加文件先删掉。
//
// 增量：目录里的 `.pull-state.json` 记每个 donorId 每样文件已拉到的 etag，清单里 etag 没变的不再下载；变了的先写临时文件
// 再改名（中断不留半截），下载回的 ETag 必须等于清单里的（之间被换了的这次不收）。删除：已撤回的捐赠者、以及本地有而
// 清单里没有的（撤回、用户关掉「词与查词数据」、或 .revlog 重传使旧内容作废等客户端补传），这个 donorId 的本地文件
// （数据与 meta）全部删掉。退出码 0 = 全部同步完；有下载失败的退 1（已成功的照常落盘，下次接着拉）。

import { mkdir, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { enableEnvProxy, envFetch } from './env_proxy.mjs';

const DEFAULT_BASE = 'https://rank.fushi.moe';
const DEFAULT_OUT = 'D:\\fushi-train\\data\\donations';
const STATE_FILE = '.pull-state.json';
const DONOR_ID_RE = /^[0-9a-f]{32}$/;

/**
 * 一个捐赠者在本地的全部文件（撤回 / 内容删掉时一起删）。`file` 是数据文件、`meta` 是它旁边的版本文件（训练端核对用）。
 * 顺序就是下载顺序：先 .revlog，再附加文件，最后内容密文（中途失败时，内容的 meta 里 revlogUpdatedAt 对不上本地 .revlog，
 * 训练端据此跳过这份）。
 */
export const PARTS = Object.freeze([
  { name: 'revlog', file: '.revlog', meta: '.revlog.meta.json' },
  { name: 'extras', file: '.extras.json.gz', meta: null },
  { name: 'content', file: '.content.age', meta: '.content.meta.json' },
]);

/** 本地文件名后缀（数据 + meta）：认领目录里哪些文件属于某个 donorId。 */
const SUFFIXES = PARTS.flatMap((p) => (p.meta ? [p.file, p.meta] : [p.file]));

/**
 * @param {string[]} argv
 * @returns {{out: string, base: string}}
 */
export function parseArgs(argv) {
  let base = process.env.LEADERBOARD_URL || DEFAULT_BASE;
  let out = process.env.FUSHI_DONATIONS_DIR || DEFAULT_OUT;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--base') {
      base = argv[++i];
      if (!base) throw new Error('--base needs a value');
    } else if (a === '--out') {
      out = argv[++i];
      if (!out) throw new Error('--out needs a value');
    } else {
      throw new Error(`unknown argument: ${a}`);
    }
  }
  return { out, base: base.replace(/\/+$/, '') };
}

/**
 * 清单里一个捐赠者的三样文件（没有附加文件时 extras 为 null）。
 * @param {any} f 清单条目
 * @returns {Record<'revlog' | 'extras' | 'content', {etag: string, bytes?: number, updatedAt: number, path: string} | null>}
 */
export function partsOf(f) {
  return {
    revlog: f.revlog || null,
    extras: f.extras || null,
    content: { etag: f.etag, bytes: f.bytes, updatedAt: f.updatedAt, path: f.path },
  };
}

/** 旧版状态（donorId → 内容 etag 字符串）读成新形状。 */
function stateOf(v) {
  if (typeof v === 'string') return { content: v };
  return v && typeof v === 'object' ? v : {};
}

/**
 * 对比清单与本地，算出每个捐赠者要下载哪几样、要整个删掉哪些捐赠者（纯函数）。
 * @param {{files: any[], withdrawn?: {donorId: string}[]}} manifest
 * @param {Record<string, any>} state donorId → {revlog?, extras?, content?}（已拉到的 etag）
 * @param {Record<string, string[]>} local donorId → 本地已有的 part 名
 * @returns {{download: {donorId: string, parts: string[], dropExtras: boolean}[], remove: string[]}}
 */
export function planSync(manifest, state, local) {
  const withdrawn = new Set((manifest.withdrawn || []).map((w) => w.donorId));
  const wanted = new Set(manifest.files.map((f) => f.donorId).filter((id) => !withdrawn.has(id)));
  const download = [];
  for (const f of manifest.files) {
    if (!wanted.has(f.donorId)) continue;
    const s = stateOf(state[f.donorId]);
    const have = new Set(local[f.donorId] || []);
    const parts = Object.entries(partsOf(f))
      .filter(([name, p]) => p && (s[name] !== p.etag || !have.has(name)))
      .map(([name]) => name);
    // 服务端没有附加文件了（.revlog 重传后还没补传）：本地那份对齐的是旧 .revlog，删掉。
    const dropExtras = !f.extras && (have.has('extras') || s.extras !== undefined);
    if (parts.length || dropExtras) download.push({ donorId: f.donorId, parts, dropExtras });
  }
  const remove = [...new Set([...Object.keys(local), ...Object.keys(state)])].filter((id) => !wanted.has(id));
  return { download, remove };
}

async function readState(out) {
  try {
    const v = JSON.parse(await readFile(join(out, STATE_FILE), 'utf8'));
    return v && typeof v === 'object' && !Array.isArray(v) ? v : {};
  } catch {
    return {};
  }
}

/**
 * 目录里每个 donorId 已有的完整文件（part 名）：有 meta 的那几样要数据与 meta 都在才算有（旧版脚本只落了密文、没写
 * meta 的，下次补下一遍）。只有 meta 或残缺的也认领这个 donorId（删除时一起清掉）。
 */
async function localFilesOf(out) {
  const names = new Set(await readdir(out).catch(() => []));
  /** @type {Record<string, string[]>} */
  const local = {};
  for (const n of names) {
    const suffix = SUFFIXES.find((s) => n.endsWith(s) && DONOR_ID_RE.test(n.slice(0, -s.length)));
    if (suffix) local[n.slice(0, -suffix.length)] ||= [];
  }
  for (const [id, have] of Object.entries(local)) {
    for (const p of PARTS) {
      if (names.has(`${id}${p.file}`) && (!p.meta || names.has(`${id}${p.meta}`))) have.push(p.name);
    }
  }
  return local;
}

async function removeDonor(out, id) {
  for (const s of SUFFIXES) await rm(join(out, `${id}${s}`), { force: true });
}

/** meta 文件内容（训练端核对本地文件版本）。 */
function metaOf(name, f) {
  if (name === 'revlog') return { updatedAt: f.revlog.updatedAt };
  if (name === 'content') return { updatedAt: f.updatedAt, revlogUpdatedAt: f.revlogUpdatedAt };
  return null;
}

/** 先写临时文件再改名（中断不留半截）。 */
async function writeAtomic(path, data) {
  const tmp = `${path}.part`;
  await writeFile(tmp, data);
  await rename(tmp, path);
}

/**
 * 同步一次。fetchFn 可注入（测试）；`auth` 是完整的 Authorization 头值。
 * @returns {Promise<{downloaded: string[], removed: string[], failed: string[], unchanged: number}>}
 */
export async function pullContent({ out, base, auth, fetchFn = envFetch() }) {
  await mkdir(out, { recursive: true });
  const headers = { Authorization: auth };
  const res = await fetchFn(`${base}/v1/admin/srs-donations/content`, { headers });
  if (!res.ok) throw new Error(`HTTP ${res.status}: ${await res.text()}`);
  const manifest = await res.json();
  if (manifest.format !== 'fushi-srs-donation-content' || !Array.isArray(manifest.files)) {
    throw new Error('unexpected manifest format');
  }
  const rawState = await readState(out);
  /** @type {Record<string, any>} */
  const state = {};
  for (const [id, v] of Object.entries(rawState)) state[id] = stateOf(v);
  const { download, remove } = planSync(manifest, state, await localFilesOf(out));
  const byId = new Map(manifest.files.map((f) => [f.donorId, f]));

  const removed = [];
  for (const id of remove) {
    await removeDonor(out, id);
    delete state[id];
    removed.push(id);
  }
  const downloaded = [];
  const failed = [];
  for (const { donorId: id, parts, dropExtras } of download) {
    const f = byId.get(id);
    const all = partsOf(f);
    const s = (state[id] ||= {});
    // 换了 .revlog 或服务端已没有附加文件：本地旧附加文件对齐的是旧 .revlog，先删（新的若有随后下载）。
    if (dropExtras || parts.includes('revlog')) {
      await rm(join(out, `${id}.extras.json.gz`), { force: true });
      delete s.extras;
    }
    try {
      for (const part of PARTS) {
        if (!parts.includes(part.name)) continue;
        const p = all[part.name];
        const r = await fetchFn(`${base}${p.path}`, { headers });
        if (!r.ok) throw new Error(`${part.name}: HTTP ${r.status}`);
        // 清单与下载之间文件被换了：这次不收（meta 会对不上字节），下次再拉。
        const etag = r.headers.get('ETag');
        if (etag !== p.etag) throw new Error(`${part.name}: etag ${etag} != ${p.etag}`);
        const buf = Buffer.from(await r.arrayBuffer());
        if (p.bytes !== undefined && buf.length !== p.bytes) throw new Error(`${part.name}: size ${buf.length} != ${p.bytes}`);
        await writeAtomic(join(out, `${id}${part.file}`), buf);
        const meta = metaOf(part.name, f);
        if (part.meta) await writeAtomic(join(out, `${id}${part.meta}`), `${JSON.stringify(meta)}\n`);
        s[part.name] = p.etag;
      }
      if (parts.length) downloaded.push(id);
    } catch (e) {
      failed.push(id);
      console.error(`${id}: ${e && e.message ? e.message : e}`);
    }
  }
  await writeFile(join(out, STATE_FILE), `${JSON.stringify(state, null, 2)}\n`);
  const touched = new Set(download.filter((d) => d.parts.length).map((d) => d.donorId));
  return { downloaded, removed, failed, unchanged: manifest.files.length - touched.size };
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const user = process.env.ADMIN_USER;
  const pass = process.env.ADMIN_PASS;
  if (!user || !pass) {
    console.error('ADMIN_USER / ADMIN_PASS must be set');
    process.exit(2);
  }
  const auth = `Basic ${Buffer.from(`${user}:${pass}`).toString('base64')}`;
  const r = await pullContent({ ...args, auth });
  console.log(`out=${args.out} downloaded=${r.downloaded.length} removed=${r.removed.length} unchanged=${r.unchanged} failed=${r.failed.length}`);
  if (r.failed.length) process.exit(1);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  Promise.resolve().then(() => {
    enableEnvProxy();
    return main();
  }).catch((e) => {
    console.error(e && e.message ? e.message : e);
    process.exit(1);
  });
}
