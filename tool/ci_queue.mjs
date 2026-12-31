#!/usr/bin/env node
// GitHub Actions 队列：哪些 run 没人要了、还要的等了多久。判据只写在这里，两处用：
//
//   node tool/ci_queue.mjs stale
//       打印该撤的 run（id、head 仓库、分支、workflow 路径、名字，制表符分隔），不改任何东西。
//       supersede-develop-releases.yml 经 tool/cleanup_pr_ci.sh 用它。
//   node tool/ci_queue.mjs sweep [--dry-run] [--state <文件>]
//       用本机的 gh 登录撤掉它们，并记下还要的等了多久。主人的电脑每 10 分钟跑一次
//       （tool/claude_hooks/ci_red_watch.mjs --sweep）：GitHub 排队时，托管的清理 job 自己也在排队。
//       等太久记成一段 actions-backlog，由 services/leaderboard/scripts/sched_health.mjs 登记成反馈、恢复自动结案。
//
// 主力是并发组：GitHub 建 run 时就撤，见 docs/agent/ci.md「过期 run」。这里收它撤不到的。只用 Node 内置模块。

import { execFile } from 'node:child_process';
import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';

const REPO = process.env.REPO || 'hajisensai/Fushi';
/** PR 关闭时才跑的清理：它的 PR 永远是关着的。 */
export const KEPT = ['.github/workflows/cache-cleanup.yml'];
const MINUTE = 60_000;
/** 还要的 run 领机器等到这么久就登记：2026-12-31 主人报的积压是 40 分钟以上。 */
export const LONG_MS = 40 * MINUTE;
/** 最久的一条降到这么久以内才算好了，免得在阈值上来回开关。 */
export const FINE_MS = 20 * MINUTE;
/** 普通 cancel 停不下 always() job；过了这么久还在就 force-cancel（cleanup_pr_ci.sh 等 90 秒）。 */
export const FORCE_MS = 90_000;
/** 一次最多撤这么多条：GitHub 限每分钟约 80 个写请求。 */
export const MOST = 200;
const WAITING = ['requested', 'waiting', 'pending', 'queued'];

/** @typedef {{ id: number, status: string, event: string, head_branch: string, head_sha: string, path: string,
 *   name: string, created_at: string, head_repository: { full_name: string } | null }} Run */
/** @typedef {{ head: { ref: string, sha: string, repo: { full_name: string } | null } }} Pull */

const repoOf = (it) => it?.full_name ?? '?';

/**
 * 没人要了的 run 和原因。[runs]：还没结束的；[pulls]：**之后**列的开着的 PR（中间新开的 PR 在后一份里有、
 * 前一份里没有 run）。
 * @param {Run[]} runs @param {Pull[]} pulls @returns {{ run: Run, why: string }[]}
 */
export function staleRuns(runs, pulls) {
  // 分支名不唯一：别的 fork 也有 develop，连仓库一起比。
  const heads = new Map();
  for (const { head } of pulls) {
    const key = `${repoOf(head.repo)}\t${head.ref}`;
    heads.set(key, (heads.get(key) ?? new Set()).add(head.sha));
  }
  const out = [];
  const waiting = new Map();
  for (const run of runs) {
    if (run.event === 'pull_request' || run.event === 'pull_request_target') {
      if (KEPT.includes(run.path)) continue;
      const head = `${repoOf(run.head_repository)}\t${run.head_branch}`;
      const shas = heads.get(head);
      if (!shas) out.push({ run, why: 'PR 已经关了' });
      // 要看见新提交的 run 才算旧：PR 列表可能还没跟上刚推的提交。
      else if (!shas.has(run.head_sha) && runs.some((r) => r.event === run.event && r.path === run.path
          && `${repoOf(r.head_repository)}\t${r.head_branch}` === head && shas.has(r.head_sha))) {
        out.push({ run, why: 'PR 推了新提交' });
      }
    } else if (run.event === 'push' && run.head_branch === 'develop' && WAITING.includes(run.status)) {
      waiting.set(run.path, [...(waiting.get(run.path) ?? []), run]);
    }
  }
  // develop：每条 workflow 留最早和最新的。最早的排得最靠前，撤了它，连续合入时就永远轮不到。
  for (const list of waiting.values()) {
    list.sort((a, b) => Date.parse(a.created_at) - Date.parse(b.created_at) || a.id - b.id);
    for (const run of list.slice(1, -1)) out.push({ run, why: '被后面的提交取代' });
  }
  return out;
}

/**
 * 看一次还要的 run 等了多久。[memo] 是上一次的返回值。`queued` 才是在等机器；`pending` 是在等自己并发组里的
 * 前一条，那条要跑多久与积压无关。从第一次看见它在等机器算起，所以只会少算。
 * @param {any} memo @param {Run[]} wanted @param {number} now
 */
export function look(memo, wanted, now) {
  const seen = {};
  for (const run of wanted) if (run.status === 'queued') seen[run.id] = memo?.seen?.[run.id] ?? now;
  const waits = Object.values(seen).map((at) => now - at);
  const worst = Math.max(0, ...waits);
  const episodes = (memo?.episodes ?? []).slice(-10).map((e) => ({ ...e }));
  const open = episodes.at(-1)?.endedMs === undefined ? episodes.at(-1) : undefined;
  if (worst >= LONG_MS || (open && worst >= FINE_MS)) {
    const facts = { minutes: Math.round(worst / MINUTE) };
    if (open) Object.assign(open, { lastMs: now, count: Math.max(open.count, waits.length), facts });
    else episodes.push({ rule: 'actions-backlog', target: 'github', sinceMs: now - worst, lastMs: now, count: waits.length, facts });
  } else if (open) {
    open.endedMs = now;
  }
  return { v: 1, seen, asked: memo?.asked ?? {}, episodes };
}

/** @param {string[]} args */
function gh(args) {
  return new Promise((resolve, reject) => {
    execFile('gh', ['api', ...args], { windowsHide: true, timeout: 60_000, maxBuffer: 64 << 20 },
      (error, stdout) => (error ? reject(error) : resolve(stdout)));
  });
}

/** 列表接口的全部页；失败抛出，不当成空。 */
async function all(ask, route, key) {
  const out = [];
  for (let page = 1; ; page += 1) {
    const said = JSON.parse(await ask([`repos/${REPO}/${route}&per_page=100&page=${page}`]));
    const items = key ? said[key] : said;
    out.push(...items);
    if (items.length < 100) return out;
  }
}

/** 只按状态查、分支在这边比：runs 接口带 branch= 回过过期的结果。 */
export async function read(ask = gh) {
  const runs = new Map();
  for (const status of [...WAITING, 'in_progress']) {
    for (const run of await all(ask, `actions/runs?status=${status}`, 'workflow_runs')) runs.set(run.id, run);
  }
  return { runs: [...runs.values()], pulls: await all(ask, 'pulls?state=open') };
}

/**
 * 撤掉没人要的，记下还要的等了多久。[ask] 换成假的就能测。
 * @returns {Promise<{ memo: any, said: string, quiet: boolean }>} quiet：什么都没做、也没有新情况，不值得记日志
 */
export async function sweep(memo, { ask = gh, now = Date.now(), dryRun = false, pause = sleep } = {}) {
  const { runs, pulls } = await read(ask);
  const stale = staleRuns(runs, pulls);
  const gone = new Set(stale.map(({ run }) => run.id));
  const next = look(memo, runs.filter((run) => !gone.has(run.id)), now);
  const asked = {};
  const counts = new Map();
  let refused = 0;
  for (const { run, why } of stale.slice(0, MOST)) {
    const before = next.asked[run.id];
    const verb = before !== undefined && now - before >= FORCE_MS ? 'force-cancel' : 'cancel';
    if (!dryRun) {
      try {
        await ask(['-X', 'POST', `repos/${REPO}/actions/runs/${run.id}/${verb}`]);
        asked[run.id] = before ?? now;
      } catch {
        // 多半刚好跑完了；真撤不掉的（没有权限）看下面的数。
        refused += 1;
        if (before !== undefined) asked[run.id] = before;
        continue;
      } finally {
        await pause(300);
      }
    }
    counts.set(why, (counts.get(why) ?? 0) + 1);
  }
  next.asked = asked;
  const waiting = Object.values(next.seen);
  const did = [...counts].map(([why, n]) => `${why} ${n} 条`);
  const parts = [
    did.length ? `${dryRun ? '会撤' : '撤掉'}：${did.join('、')}` : '',
    refused ? `没撤成 ${refused} 条` : '',
    `还要的在等机器 ${waiting.length} 条，最久 ${Math.round(Math.max(0, ...waiting.map((at) => now - at)) / MINUTE)} 分钟`,
  ];
  const turned = JSON.stringify(next.episodes.map((e) => [e.sinceMs, e.endedMs])) !== JSON.stringify((memo?.episodes ?? []).map((e) => [e.sinceMs, e.endedMs]));
  return { memo: next, said: parts.filter(Boolean).join('；'), quiet: !did.length && !refused && !turned };
}

function readJson(file) {
  try {
    return JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

async function main(args) {
  if (args[0] === 'stale') {
    const { runs, pulls } = await read();
    for (const { run } of staleRuns(runs, pulls)) {
      console.log([run.id, repoOf(run.head_repository), run.head_branch, run.path, run.name].join('\t'));
    }
  } else if (args[0] === 'sweep') {
    const at = args.indexOf('--state');
    let file = at >= 0 ? args[at + 1] : undefined;
    if (!file) {
      const health = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'services', 'leaderboard', 'scripts', 'sched_health.mjs');
      const { actionsFileOf, stateDirOf } = await import(pathToFileURL(health).href);
      file = actionsFileOf(stateDirOf(process.env));
    }
    const dryRun = args.includes('--dry-run');
    const { memo, said, quiet } = await sweep(readJson(file), { dryRun });
    if (!dryRun) {
      mkdirSync(path.dirname(file), { recursive: true });
      writeFileSync(`${file}.tmp`, JSON.stringify(memo));
      renameSync(`${file}.tmp`, file);
    }
    if (dryRun || !quiet) console.log(said);
  } else {
    throw new Error('用法：ci_queue.mjs stale | sweep [--dry-run] [--state <文件>]');
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main(process.argv.slice(2)).catch((error) => {
    console.error(String(error.message).split('\n')[0]);
    process.exitCode = 1;
  });
}
