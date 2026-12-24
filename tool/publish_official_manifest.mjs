#!/usr/bin/env node

/*
 * 把某通道的更新清单（和它的签名版）放上官网 fushi.moe。
 *
 * 客户端把官网当可信来源（update_checker_net.dart 的 UpdateOrigin），所以这里守三条：
 *   1. 正式版的包镜像在 R2：清单里每个包都能从官网取到了，才换清单。超过单文件上限的包本来就
 *      不镜像，不等它。测试版 / 调试版的包不镜像，客户端按 tag 形状知道不去官网取
 *      （officialR2UrlForUpdateAsset），清单直接换。
 *   2. 不倒退：官网上那份的发布序号 / 签名时刻更新，就不覆盖。撤回坏版本时维护者手动运行
 *      workflow 并勾 allow_rollback。
 *   3. 说不清的一律不动旧清单：读不到官网现状、签名版对不上清单原文，都直接失败。
 *
 * 输入是 update-manifest 分支最新提交里的两个文件；同一通道由 workflow 的 concurrency 串行。
 */

import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

export const CHANNELS = Object.freeze(['stable', 'beta', 'debug']);
/** R2 里的「目录」：官网的 /releases/v/<tag>/<name>?src=r2 直接按 releases/<tag>/<name> 取。 */
const KEY_PREFIX = 'releases/update-manifest/';
const SITE = 'https://fushi.moe';

export function manifestNames(channel) {
  if (!CHANNELS.includes(channel)) throw new Error(`unknown channel: ${channel}`);
  return { plain: `latest-${channel}-fushi.json`, signed: `latest-${channel}-fushi.signed.json` };
}

function parseObject(text, what) {
  const value = JSON.parse(text);
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error(`${what} is not a JSON object`);
  }
  return value;
}

function safeInt(value, what) {
  if (!Number.isSafeInteger(value)) throw new Error(`${what} is not an integer`);
  return value;
}

/** 官网上这个包的地址：release tag 取自 GitHub 直链，与客户端同一口径。 */
export function officialAssetUrl(asset) {
  const url = new URL(asset.browser_download_url);
  const parts = url.pathname.split('/').filter(Boolean).map(decodeURIComponent);
  if (url.hostname !== 'github.com' || parts.length !== 6 || parts[3] !== 'download') {
    throw new Error(`unexpected asset URL: ${asset.browser_download_url}`);
  }
  return `${SITE}/releases/v/${encodeURIComponent(parts[4])}/${encodeURIComponent(parts[5])}?src=r2`;
}

/**
 * 决定并执行一次发布。
 *
 * @param {object} input
 * @param {string} input.channel stable | beta | debug
 * @param {string} input.plain 清单原文
 * @param {string | null} input.signed 签名清单原文；还没启用签名时为 null
 * @param {number} input.maxAssetBytes 包镜像的单文件上限
 * @param {boolean} [input.allowRollback]
 * @param {object} io
 * @param {(key: string) => string | null} io.get R2 对象原文；null = 确实不存在；读不到要抛
 * @param {(key: string, text: string) => void} io.put
 * @param {(url: string) => Promise<number | null>} io.officialSize 官网上的字节数；取不到为 null
 * @returns {Promise<{ state: string, detail: string }>}
 */
export async function publishOfficialManifest(input, io) {
  const names = manifestNames(input.channel);
  const manifest = parseObject(input.plain, names.plain);
  const sequence = safeInt(manifest.releaseSequence, 'releaseSequence');
  if (!Array.isArray(manifest.assets) || manifest.assets.length === 0) {
    throw new Error('manifest has no assets');
  }

  let signedAt = null;
  if (input.signed !== null) {
    const envelope = parseObject(input.signed, names.signed);
    signedAt = safeInt(envelope.signedAt, 'signedAt');
    if (Buffer.from(String(envelope.payload), 'base64').toString('utf8') !== input.plain) {
      throw new Error(`${names.signed} does not sign the current ${names.plain}; sign it again`);
    }
  }

  const currentPlain = io.get(KEY_PREFIX + names.plain);
  const currentSigned = io.get(KEY_PREFIX + names.signed);
  if (currentSigned !== null) {
    if (signedAt === null) throw new Error(`${names.signed} is live on the site but missing here`);
    // 撤回也要用更新的签名时刻重签，否则客户端会当成重放拒收，所以不受 allowRollback 影响。
    const live = safeInt(parseObject(currentSigned, 'live signed manifest').signedAt, 'live signedAt');
    if (live > signedAt) return { state: 'kept', detail: `site has signedAt ${live}` };
  }
  if (currentPlain !== null && !input.allowRollback) {
    const live = safeInt(
      parseObject(currentPlain, 'live manifest').releaseSequence,
      'live releaseSequence',
    );
    if (live > sequence) return { state: 'kept', detail: `site has sequence ${live}` };
  }
  if (currentPlain === input.plain && currentSigned === input.signed) {
    return { state: 'unchanged', detail: String(manifest.tag) };
  }

  if (input.channel === 'stable') {
    const missing = [];
    for (const asset of manifest.assets) {
      if (safeInt(asset.size, `${asset.name} size`) > input.maxAssetBytes) continue;
      if ((await io.officialSize(officialAssetUrl(asset))) !== asset.size) missing.push(asset.name);
    }
    if (missing.length > 0) {
      return { state: 'waiting', detail: `not on the site yet: ${missing.join(', ')}` };
    }
  }

  if (input.signed !== null) io.put(KEY_PREFIX + names.signed, input.signed);
  io.put(KEY_PREFIX + names.plain, input.plain);
  return { state: 'published', detail: `${manifest.tag} (sequence ${sequence})` };
}

/** `wrangler r2 object get` 的结果 → 对象是否确实不存在；别的失败一律抛，不当成空。 */
export function isMissingObject({ status, output }) {
  if (status === 0) return false;
  if (output.includes('The specified key does not exist')) return true;
  throw new Error(`cannot read the live manifest from R2:\n${output}`);
}

function wranglerIo(bucket, dir) {
  const run = (args) => {
    const r = spawnSync('./node_modules/.bin/wrangler', ['r2', 'object', ...args, '--remote'], {
      encoding: 'utf8',
    });
    if (r.error) throw r.error;
    return { status: r.status, output: `${r.stdout}${r.stderr}` };
  };
  return {
    get(key) {
      const file = join(dir, 'live.json');
      rmSync(file, { force: true });
      if (isMissingObject(run(['get', `${bucket}/${key}`, '--file', file]))) return null;
      return readFileSync(file, 'utf8');
    },
    put(key, text) {
      const file = join(dir, 'next.json');
      writeFileSync(file, text);
      const { status, output } = run([
        ...['put', `${bucket}/${key}`, '--file', file],
        ...['--content-type', 'application/json'],
      ]);
      if (status !== 0) throw new Error(`cannot write ${key}:\n${output}`);
    },
    async officialSize(url) {
      const res = await fetch(url, {
        method: 'HEAD',
        redirect: 'manual',
        signal: AbortSignal.timeout(30_000),
      });
      return res.status === 200 ? Number(res.headers.get('content-length')) : null;
    },
  };
}

async function main() {
  const { CHANNEL, BUCKET, MAX_ASSET_MB, MANIFEST_DIR, ALLOW_ROLLBACK } = process.env;
  if (!BUCKET || !MANIFEST_DIR || !(Number(MAX_ASSET_MB) > 0)) throw new Error('missing env');
  const names = manifestNames(CHANNEL);
  const signedPath = join(MANIFEST_DIR, names.signed);
  const dir = mkdtempSync(join(tmpdir(), 'official-manifest-'));
  try {
    const { state, detail } = await publishOfficialManifest(
      {
        channel: CHANNEL,
        plain: readFileSync(join(MANIFEST_DIR, names.plain), 'utf8'),
        signed: existsSync(signedPath) ? readFileSync(signedPath, 'utf8') : null,
        maxAssetBytes: Number(MAX_ASSET_MB) * 1024 * 1024,
        allowRollback: ALLOW_ROLLBACK === 'true',
      },
      wranglerIo(BUCKET, dir),
    );
    const level = state === 'waiting' || state === 'kept' ? 'warning' : 'notice';
    console.log(`::${level} title=Official manifest ${state}::${CHANNEL}: ${detail}`);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main();
