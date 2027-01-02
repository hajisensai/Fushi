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
// 手动发版（测试版 / 正式版）也在这里让路：正在发的那一轮有 job 领不到机器时，撤掉更旧提交的 push 轮和注定
// 发不出去的旧手动轮（staleReleases）。触发方（fushi/tool/cloud_release.dart）触发完就在主人的电脑上跑一次
// sweep，不用托管机器，所以排队时照样有效；之后每 10 分钟的那一次接着看。
//
// sweep 还删用完的 `ship-*` 标签：对指定提交发版时临时打的（cloud_release.dart），dispatch 只收分支或标签。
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
/** job 领机器平时几秒；等了这么久才算机器不够。 */
export const STARVED_MS = MINUTE;
/** `ship-*` 标签没有未完的 run 这么久才删：刚打上、run 还没列出来的不能删。 */
export const SHIPPED_MS = 30 * MINUTE;
const RELEASE = '.github/workflows/release.yml';
const DESKTOP = '.github/workflows/release-desktop.yml';
/** 发版 workflow：各自有专门的并发 / 取消 / 让路规则，通用排队清理不碰发版运行与发布序列。 */
export const isReleaseWorkflow = (wfPath) => /^\.github\/workflows\/release(?:-[^/]+)?\.yml$/.test(wfPath ?? '');
/** 往外发的 job：轮到它了（在跑或在排队），那一轮就不能撤。 */
const PUBLISHING = /^(publish|publish-android|testflight|mark-publishable)( \/|$)/;
/** 发包门要绿的 job（release.yml 的 mark-publishable 的 needs）。 */
const GATE = /^(build|tests)( |$)/;
const WAITING = ['requested', 'waiting', 'pending', 'queued'];

/** @typedef {{ id: number, status: string, event: string, head_branch: string, head_sha: string, path: string,
 *   name: string, run_attempt?: number, created_at: string, head_repository: { full_name: string } | null }} Run */
/** @typedef {{ head: { ref: string, sha: string, repo: { full_name: string } | null } }} Pull */

const repoOf = (it) => it?.full_name ?? '?';
const repoKeyOf = (it) => repoOf(it).toLowerCase();
const runOrder = (a, b) => (Date.parse(a.created_at) || 0) - (Date.parse(b.created_at) || 0) || a.id - b.id;

/**
 * 没人要了的 run 和原因。[runs]：还没结束的；[pulls]：**之后**列的开着的 PR（中间新开的 PR 在后一份里有、
 * 前一份里没有 run）。
 * @param {Run[]} runs @param {Pull[]} pulls @returns {{ run: Run, why: string }[]}
 */
export function staleRuns(runs, pulls) {
  // 分支名不唯一：别的 fork 也有 develop，连仓库一起比（GitHub 仓库名大小写不敏感）。
  const heads = new Map();
  for (const { head } of pulls) {
    const key = `${repoKeyOf(head.repo)}\t${head.ref}`;
    heads.set(key, (heads.get(key) ?? new Set()).add(head.sha));
  }
  const out = [];
  const develop = new Map();
  // 重跑（第二次起的尝试）是有人点名要那个提交的结果，不是排在队里等着被更新的提交顶掉的。
  const superseded = (run) => {
    if (!(run.run_attempt > 1)) out.push({ run, why: '被后面的提交取代' });
  };
  for (const run of runs) {
    if (run.event === 'pull_request' || run.event === 'pull_request_target') {
      if (KEPT.includes(run.path)) continue;
      const head = `${repoKeyOf(run.head_repository)}\t${run.head_branch}`;
      const shas = heads.get(head);
      if (!shas) out.push({ run, why: 'PR 已经关了' });
      // 要看见新提交的 run 才算旧：PR 列表可能还没跟上刚推的提交。
      else if (!shas.has(run.head_sha) && runs.some((r) => r.event === run.event && r.path === run.path
          && `${repoKeyOf(r.head_repository)}\t${r.head_branch}` === head && shas.has(r.head_sha))) {
        out.push({ run, why: 'PR 推了新提交' });
      }
    } else if (run.event === 'push' && run.head_branch === 'develop'
        && !isReleaseWorkflow(run.path) && !KEPT.includes(run.path)) {
      if (run.status !== 'in_progress' && !WAITING.includes(run.status)) continue;
      let group = develop.get(run.path);
      if (!group) develop.set(run.path, group = { running: [], waiting: [] });
      (run.status === 'in_progress' ? group.running : group.waiting).push(run);
    }
  }
  // develop 非发版 workflow：
  // * 尚无在跑的 run 时，留最早和最新的等待 run（最早的排在 runner 队首，撤了它连续合入时永远轮不到），撤中间的；
  // * 已有在跑的 run 时，撤掉比最新在跑更旧的提交（重叠在跑与等待）以及排在后面的旧 pending，只留最新提交。
  for (const { running, waiting } of develop.values()) {
    running.sort(runOrder);
    waiting.sort(runOrder);
    if (!running.length) {
      for (const run of waiting.slice(1, -1)) superseded(run);
      continue;
    }
    const newestRunning = running.at(-1);
    for (const run of running.slice(0, -1)) {
      if (run.head_sha !== newestRunning.head_sha) superseded(run);
    }
    const newerWaiting = [];
    for (const run of waiting) {
      if (runOrder(run, newestRunning) < 0 && run.head_sha !== newestRunning.head_sha) {
        superseded(run);
      } else {
        newerWaiting.push(run);
      }
    }
    if (newerWaiting.length >= 2) {
      const cut = newerWaiting[0].status === 'pending' ? newerWaiting.slice(0, -1) : newerWaiting.slice(1, -1);
      for (const run of cut) superseded(run);
    }
  }
  return out;
}

/**
 * 手动发版的通道；别的 run（push、release 事件、只构建、只传 TestFlight）没有。接口不给 dispatch 的输入，
 * 所以两条 workflow 把它写在 run-name 里。
 * @param {any} run @returns {string | undefined}
 */
export const channelOf = (run) => (run.event === 'workflow_dispatch' && (run.path === RELEASE || run.path === DESKTOP)
  ? /^Release (beta|formal)$/.exec(run.display_title ?? '')?.[1] : undefined);

/**
 * 手动发版有 job 在等机器时该让路的 run（发包门已经红了的那些发不出去，不算在等）：
 *   - 更旧提交的 develop push 轮；
 *   - 同通道更旧提交、发包门已经红了的手动轮；
 *   - 发包门已经红了的那个提交的手动桌面轮：编出来也发不了。
 * 正在发布 / 传 TestFlight 或正排队等着发的、更新提交的、release 事件的都不撤；问不清楚的也不撤。
 * @param {any[]} runs @param {(args: string[]) => Promise<string>} ask @param {number} now
 * @returns {Promise<{ run: any, why: string }[]>}
 */
export async function staleReleases(runs, ask, now = Date.now()) {
  const known = new Map();
  const once = (key, get) => {
    if (!known.has(key)) known.set(key, get().catch(() => null));
    return known.get(key);
  };
  const jobsOf = (id) => once(`jobs ${id}`, () => all(ask, `actions/runs/${id}/jobs?filter=latest`, 'jobs'));
  const older = async (a, b) => a !== b
    && (await once(`${a} ${b}`, async () => JSON.parse(await ask([`repos/${REPO}/compare/${b}...${a}?per_page=1`]))))?.status === 'behind';
  const gateRed = (sha) => once(`gate ${sha}`, async () => {
    const { statuses } = JSON.parse(await ask([`repos/${REPO}/commits/${sha}/status?per_page=100`]));
    if (statuses.some((s) => s.context === 'release-gate' && s.state === 'success')) return false;
    let red = false;
    for (const run of await all(ask, `actions/workflows/release.yml/runs?head_sha=${sha}`, 'workflow_runs')) {
      const jobs = await jobsOf(run.id);
      if (!jobs) return false;
      if (jobs.some((j) => GATE.test(j.name) && ['failure', 'timed_out'].includes(j.conclusion))) red = true;
      // 同一提交还有一轮没红，它可能会绿。
      else if (run.status !== 'completed') return false;
    }
    return red;
  });
  const manual = [];
  for (const run of runs) {
    if (channelOf(run) && (await jobsOf(run.id))?.some((j) => j.status === 'queued' && now - Date.parse(j.created_at) >= STARVED_MS)
        && await gateRed(run.head_sha) === false) manual.push(run);
  }
  if (!manual.length) return [];
  const out = [];
  for (const run of runs) {
    const channel = channelOf(run);
    let why = '';
    if (run.event === 'push' && run.head_branch === 'develop' && (run.path === RELEASE || run.path === DESKTOP)) {
      // 发的就是这个提交时留着：它正编的包、正跑的测试，那一轮发版用得上。
      if (!manual.some((m) => m.head_sha === run.head_sha)) {
        for (const m of manual) if (await older(run.head_sha, m.head_sha)) why = '给更新提交的手动发版让机器';
      }
    } else if (channel && await gateRed(run.head_sha)) {
      if (run.path === DESKTOP) why = '这个提交的发包门红了，发不出去';
      for (const m of manual) {
        if (!why && channelOf(m) === channel && await older(run.head_sha, m.head_sha)) why = '发包门红了，同通道又有更新的发版';
      }
    }
    if (!why) continue;
    const jobs = await jobsOf(run.id);
    if (jobs && !jobs.some((j) => PUBLISHING.test(j.name) && j.status !== 'completed')) out.push({ run, why });
  }
  return out;
}

/**
 * 用完的 `ship-*` 标签。[idle]：上一次看到的、从什么时候起没有未完的 run。成功、失败、撤掉都算完；要重跑就重新
 * 触发一次，同一提交还是同一个标签名。
 * @param {Record<string, number>} idle @param {any[]} runs 还没结束的
 * @returns {Promise<{ idle: Record<string, number>, over: string[] }>}
 */
export async function shippedTags(idle, runs, ask, now) {
  const next = {};
  const over = [];
  for (const { ref } of await all(ask, 'git/matching-refs/tags/ship-?')) {
    const tag = ref.slice('refs/tags/'.length);
    if (runs.some((run) => run.head_branch === tag)) continue;
    next[tag] = idle[tag] ?? now;
    if (now - next[tag] >= SHIPPED_MS) over.push(tag);
  }
  return { idle: next, over };
}

/** 两边各自判、合在一起，同一条只算一次。 */
async function allStale({ runs, pulls }, ask) {
  const stale = staleRuns(runs, pulls);
  const seen = new Set(stale.map(({ run }) => run.id));
  return [...stale, ...(await staleReleases(runs, ask)).filter(({ run }) => !seen.has(run.id))];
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
  const stale = await allStale({ runs, pulls }, ask);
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
  const { idle, over } = await shippedTags(memo?.tags ?? {}, runs, ask, now);
  next.tags = idle;
  for (const tag of over) {
    if (!dryRun) {
      try {
        await ask(['-X', 'DELETE', `repos/${REPO}/git/refs/tags/${tag}`]);
        delete idle[tag];
      } catch {
        refused += 1;
        continue;
      }
    }
    counts.set('用完的发版标签', (counts.get('用完的发版标签') ?? 0) + 1);
  }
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
    for (const { run } of await allStale(await read(), gh)) {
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
