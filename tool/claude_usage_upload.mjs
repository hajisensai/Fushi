#!/usr/bin/env node
// 把本机 Claude Code 的额度消耗按「UTC 日 × 模型」汇总，上传到 rank.fushi.moe/usage 展示。
// 只发计数（请求数 / input / output / 缓存读 / 缓存写），不发项目名、提示词或会话内容。
//
//   node tool/claude_usage_upload.mjs [--days 3] [--dry-run] [--projects <dir>] [--codex <dir>] [--no-detail]
//
// 另外把明细（harness × 模型 × 项目 × 主会话 / 子任务、冷启动、会话榜、模型单价）传给处理台 /dev/usage：
// 汇总在 tool/agent_usage_detail.mjs，这部分会带上项目目录名与会话 id 前 12 位（只有开发者会话能看）；--no-detail 关掉。
// 内容没变的日子不重传（~/.fushi/usage-detail-state.json 记每天上次传的内容哈希）。
//
// 配置（环境变量优先，其次 ~/.fushi/usage-upload.json）：
//   FUSHI_USAGE_TOKEN / token   服务端 secret USAGE_UPLOAD_TOKEN 的同值
//   FUSHI_USAGE_URL   / url     默认 https://rank.fushi.moe
//   FUSHI_USAGE_SOURCE / source 机器标签（小写字母数字 - _），默认主机名
//   FUSHI_USAGE_PROJECTS / projects 明细里原样显示的项目名前缀（环境变量用逗号分隔，配置文件用数组），默认 ["fushi"]；
//                               其余项目在本机换成「项目 #xxxx」代号再上传
//
// 统计口径：同一次 API 响应（message.id + requestId）在日志里会因流式落盘与 fork / 子代理复制父会话
// 出现多次，按它去重并取输出 token 最大的一条。每次上传整天的完整汇总，服务端整行覆盖，重复跑幂等。
// 只扫 mtime 在最近 --days 天内的日志：一天的数据只会在当天或之后修改过的文件里。
// 调度见 tool/install_claude_usage_upload.ps1。

import { readFileSync, readdirSync, statSync, existsSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { homedir, hostname } from 'node:os';
import { join } from 'node:path';
import { aggregateDetail, loadPriceIndex, resolvePrices } from './agent_usage_detail.mjs';

const DAY_MS = 86400 * 1000;
const MAX_ROWS = 400;
// 与服务端 services/leaderboard/src/ai_usage.js 的 MODEL_RE 同一规则：不合规的模型名在本地丢弃，
// 否则服务端整批 400，之后每次定时上传都会因同一行失败。
export const MODEL_RE = /^[A-Za-z0-9._:@/-]{1,128}$/;

/**
 * @param {string[]} argv
 * @returns {{days: number, dryRun: boolean, projects: string, codex: string, detail: boolean}}
 */
export function parseArgs(argv) {
  const out = {
    days: 3, dryRun: false, detail: true,
    projects: join(homedir(), '.claude', 'projects'),
    codex: join(homedir(), '.codex', 'sessions'),
  };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--days') out.days = Math.max(1, Math.min(400, Number(argv[++i]) || 3));
    else if (argv[i] === '--dry-run') out.dryRun = true;
    else if (argv[i] === '--projects') out.projects = argv[++i];
    else if (argv[i] === '--codex') out.codex = argv[++i];
    else if (argv[i] === '--no-detail') out.detail = false;
    else throw new Error(`unknown argument: ${argv[i]}`);
  }
  return out;
}

/** @param {string} dir @param {number} sinceMs @returns {string[]} */
function* jsonlFiles(dir, sinceMs) {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) yield* jsonlFiles(p, sinceMs);
    else if (e.name.endsWith('.jsonl') && statSync(p).mtimeMs >= sinceMs) yield p;
  }
}

/**
 * 汇总 projects 目录下最近 days 天的用量。
 * @param {string} projects
 * @param {number} days
 * @param {number} now
 * @returns {{day: string, model: string, requests: number, input: number, output: number, cacheRead: number, cacheWrite: number}[]}
 */
export function aggregate(projects, days, now = Date.now()) {
  // 对齐到 UTC 日零点：首日必须完整，否则不完整的首日会覆盖服务端上次传好的整天数据。
  const firstDay = new Date(now - days * DAY_MS).toISOString().slice(0, 10);
  const sinceMs = Date.parse(`${firstDay}T00:00:00Z`);
  /** @type {Map<string, {day: string, model: string, input: number, output: number, cacheRead: number, cacheWrite: number}>} */
  const calls = new Map();
  for (const file of jsonlFiles(projects, sinceMs)) {
    for (const line of readFileSync(file, 'utf8').split('\n')) {
      if (!line.includes('"usage"')) continue;
      let d;
      try {
        d = JSON.parse(line);
      } catch {
        continue;
      }
      const m = d.message;
      const u = m && m.usage;
      if (d.type !== 'assistant' || !u || typeof m.model !== 'string' || !MODEL_RE.test(m.model)) continue;
      const day = String(d.timestamp || '').slice(0, 10);
      if (day < firstDay) continue;
      const key = `${m.id}|${d.requestId}`;
      const rec = {
        day,
        model: m.model,
        input: u.input_tokens || 0,
        output: u.output_tokens || 0,
        cacheRead: u.cache_read_input_tokens || 0,
        cacheWrite: u.cache_creation_input_tokens || 0,
      };
      const prev = calls.get(key);
      if (!prev || rec.output >= prev.output) calls.set(key, rec);
    }
  }
  /** @type {Map<string, any>} */
  const rows = new Map();
  for (const c of calls.values()) {
    const k = `${c.day}|${c.model}`;
    let r = rows.get(k);
    if (!r) rows.set(k, (r = { day: c.day, model: c.model, requests: 0, input: 0, output: 0, cacheRead: 0, cacheWrite: 0 }));
    r.requests++;
    r.input += c.input;
    r.output += c.output;
    r.cacheRead += c.cacheRead;
    r.cacheWrite += c.cacheWrite;
  }
  return [...rows.values()].sort((a, b) => a.day.localeCompare(b.day) || a.model.localeCompare(b.model));
}

/** @returns {{token?: string, url: string, source: string, showProjects?: string[]}} */
function loadConfig() {
  let file = {};
  const p = join(homedir(), '.fushi', 'usage-upload.json');
  if (existsSync(p)) file = JSON.parse(readFileSync(p, 'utf8'));
  const source = (process.env.FUSHI_USAGE_SOURCE || file.source || hostname()).toLowerCase().replace(/[^a-z0-9_-]/g, '-').slice(0, 32);
  return {
    token: process.env.FUSHI_USAGE_TOKEN || file.token,
    url: (process.env.FUSHI_USAGE_URL || file.url || 'https://rank.fushi.moe').replace(/\/$/, ''),
    source,
    showProjects: process.env.FUSHI_USAGE_PROJECTS !== undefined
      ? process.env.FUSHI_USAGE_PROJECTS.split(',').map((s) => s.trim()).filter(Boolean)
      : Array.isArray(file.projects) ? file.projects.filter((s) => typeof s === 'string') : undefined,
  };
}

/** 明细一个请求体的目标上限（服务端收 1.5 MB）；平时几天的量远小于它，只有回补几十天才会拆成几个请求。 */
const DETAIL_BATCH_BYTES = 1000 * 1000;

/**
 * 上传明细：内容哈希和上次一样的日子跳过，其余的攒成尽量少的请求一起传（每天仍是整天覆盖）。
 * @param {{days: number, dryRun: boolean, projects: string, codex: string}} args
 * @param {{token?: string, url: string, source: string}} cfg
 * @returns {Promise<void>}
 */
async function uploadDetail(args, cfg) {
  const days = aggregateDetail({ claude: args.projects, codex: args.codex }, args.days, Date.now(),
    cfg.showProjects ? { showProjects: cfg.showProjects } : {});
  const index = await loadPriceIndex();
  const prices = index ? resolvePrices(index, [...new Set(days.flatMap((d) => d.rows.map((r) => r.model)))]) : [];
  const stateFile = join(homedir(), '.fushi', 'usage-detail-state.json');
  let state = {};
  try {
    state = JSON.parse(readFileSync(stateFile, 'utf8'));
  } catch {
    state = {};
  }
  if (state.url !== cfg.url || state.source !== cfg.source) state = { url: cfg.url, source: cfg.source, days: {} };
  const pending = [];
  for (const d of days) {
    const json = JSON.stringify(d);
    const hash = createHash('sha256').update(json).digest('hex');
    if (args.dryRun) console.log(`detail ${d.day} rows=${d.rows.length} sessions=${d.sessions.length} bytes=${json.length}`);
    else if (state.days[d.day] !== hash) pending.push({ d, hash, bytes: json.length });
  }
  if (args.dryRun) return;
  const batches = [[]];
  let size = 0;
  for (const p of pending) {
    if (batches.at(-1).length && size + p.bytes > DETAIL_BATCH_BYTES) {
      batches.push([]);
      size = 0;
    }
    batches.at(-1).push(p);
    size += p.bytes;
  }
  for (const batch of batches) {
    if (!batch.length) continue;
    const res = await fetch(`${cfg.url}/v1/ci/usage/detail`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${cfg.token}` },
      body: JSON.stringify({ source: cfg.source, days: batch.map((p) => p.d), prices }),
      signal: AbortSignal.timeout(60000),
    });
    if (!res.ok) throw new Error(`detail upload failed: HTTP ${res.status} ${await res.text()}`);
    for (const p of batch) state.days[p.d.day] = p.hash;
    // 传成一批记一批：后面的批失败了，重跑不用从头再传。
    mkdirSync(join(homedir(), '.fushi'), { recursive: true });
    writeFileSync(stateFile, JSON.stringify({ ...state }));
  }
  // 只留还在窗口里的日子。
  const keep = new Set(days.map((d) => d.day));
  for (const k of Object.keys(state.days)) if (!keep.has(k)) delete state.days[k];
  mkdirSync(join(homedir(), '.fushi'), { recursive: true });
  writeFileSync(stateFile, JSON.stringify(state));
  console.log(`detail days=${days.length} uploaded=${pending.length} requests=${batches.filter((b) => b.length).length}`);
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const rows = aggregate(args.projects, args.days);
  const cfg = loadConfig();
  console.log(`rows=${rows.length} source=${cfg.source} days=${args.days}`);
  if (args.dryRun) {
    for (const r of rows) console.log(JSON.stringify(r));
    if (args.detail) await uploadDetail(args, cfg);
    return;
  }
  if (!cfg.token) throw new Error('missing token: set FUSHI_USAGE_TOKEN or ~/.fushi/usage-upload.json');
  for (let i = 0; i < rows.length; i += MAX_ROWS) {
    const res = await fetch(`${cfg.url}/v1/ci/usage`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${cfg.token}` },
      body: JSON.stringify({ source: cfg.source, rows: rows.slice(i, i + MAX_ROWS) }),
      signal: AbortSignal.timeout(30000),
    });
    if (!res.ok) throw new Error(`upload failed: HTTP ${res.status} ${await res.text()}`);
    console.log(`uploaded ${Math.min(MAX_ROWS, rows.length - i)} rows`);
  }
  if (args.detail) await uploadDetail(args, cfg);
}

if (import.meta.url === new URL(process.argv[1], 'file://').href || process.argv[1]?.endsWith('claude_usage_upload.mjs')) {
  main().catch((e) => {
    console.error(String(e.message || e));
    process.exit(1);
  });
}
