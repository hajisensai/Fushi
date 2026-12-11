#!/usr/bin/env node
// SRS 捐赠内容密文：把服务端全部 `<donorId>.content.age`（age 密文：卡片的词 + 查词事件）增量拉到本机数据目录
// （src/srs_donations.js「管理」；设计 docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）。只落密文，解密私钥不在这里。
//
//   ADMIN_USER=… ADMIN_PASS=… node scripts/srs_content_pull.mjs [--out <目录>] [--base https://rank.fushi.moe]
//
//   --out：本机数据目录，默认 D:\fushi-train\data\donations（环境变量 FUSHI_DONATIONS_DIR 可改默认）。
//   --base：服务地址，默认环境变量 LEADERBOARD_URL，再默认 https://rank.fushi.moe。
//
// 增量：目录里的 `.pull-state.json` 记每个 donorId 已拉到的 etag，清单里 etag 没变的不再下载；变了的先写临时文件再改名
// （中断不留半截密文）。删除：已撤回的捐赠者、以及本地有而清单里没有的（撤回，或 .revlog 重传使旧内容作废、等客户端补传），
// 本地副本一并删掉。退出码 0 = 全部同步完；有下载失败的退 1（已成功的照常落盘，下次接着拉）。

import { mkdir, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const DEFAULT_BASE = 'https://rank.fushi.moe';
const DEFAULT_OUT = 'D:\\fushi-train\\data\\donations';
const STATE_FILE = '.pull-state.json';
const SUFFIX = '.content.age';
const DONOR_ID_RE = /^[0-9a-f]{32}$/;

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
 * 对比清单与本地，算出要下载 / 要删除的 donorId（纯函数）。
 * @param {{files: {donorId: string, etag: string}[], withdrawn?: {donorId: string}[]}} manifest
 * @param {Record<string, string>} state 已拉到的 donorId → etag
 * @param {string[]} localIds 目录里现有的 `<donorId>.content.age` 的 donorId
 * @returns {{download: string[], remove: string[]}}
 */
export function planSync(manifest, state, localIds) {
  const wanted = new Set(manifest.files.map((f) => f.donorId));
  const localSet = new Set(localIds);
  const download = manifest.files
    .filter((f) => state[f.donorId] !== f.etag || !localSet.has(f.donorId))
    .map((f) => f.donorId);
  const withdrawn = new Set((manifest.withdrawn || []).map((w) => w.donorId));
  const remove = [...new Set([...localIds, ...Object.keys(state)])]
    .filter((id) => !wanted.has(id) || withdrawn.has(id));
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

async function localIdsOf(out) {
  const names = await readdir(out).catch(() => []);
  return names
    .filter((n) => n.endsWith(SUFFIX) && DONOR_ID_RE.test(n.slice(0, -SUFFIX.length)))
    .map((n) => n.slice(0, -SUFFIX.length));
}

/**
 * 同步一次。fetchFn 可注入（测试）；`auth` 是完整的 Authorization 头值。
 * @returns {Promise<{downloaded: string[], removed: string[], failed: string[], unchanged: number}>}
 */
export async function pullContent({ out, base, auth, fetchFn = fetch }) {
  await mkdir(out, { recursive: true });
  const headers = { Authorization: auth };
  const res = await fetchFn(`${base}/v1/admin/srs-donations/content`, { headers });
  if (!res.ok) throw new Error(`HTTP ${res.status}: ${await res.text()}`);
  const manifest = await res.json();
  if (manifest.format !== 'fushi-srs-donation-content' || !Array.isArray(manifest.files)) {
    throw new Error('unexpected manifest format');
  }
  const state = await readState(out);
  const { download, remove } = planSync(manifest, state, await localIdsOf(out));
  const byId = new Map(manifest.files.map((f) => [f.donorId, f]));

  const removed = [];
  for (const id of remove) {
    await rm(join(out, `${id}${SUFFIX}`), { force: true });
    delete state[id];
    removed.push(id);
  }
  const downloaded = [];
  const failed = [];
  for (const id of download) {
    const f = byId.get(id);
    try {
      const r = await fetchFn(`${base}/v1/admin/srs-donations/content/${id}`, { headers });
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      const buf = Buffer.from(await r.arrayBuffer());
      if (f.bytes !== undefined && buf.length !== f.bytes) throw new Error(`size ${buf.length} != ${f.bytes}`);
      const tmp = join(out, `${id}${SUFFIX}.part`);
      await writeFile(tmp, buf);
      await rename(tmp, join(out, `${id}${SUFFIX}`));
      state[id] = f.etag;
      downloaded.push(id);
    } catch (e) {
      failed.push(id);
      console.error(`${id}: ${e && e.message ? e.message : e}`);
    }
  }
  await writeFile(join(out, STATE_FILE), `${JSON.stringify(state, null, 2)}\n`);
  return { downloaded, removed, failed, unchanged: manifest.files.length - download.length };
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
  main().catch((e) => {
    console.error(e && e.message ? e.message : e);
    process.exit(1);
  });
}
