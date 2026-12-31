#!/usr/bin/env node
// 反馈修复标记：把 commit message / 合并 PR 描述里的 `Feedback: <id>` 行登记到反馈服务。
//
// 由 .github/workflows/feedback-link.yml 在 push develop / main 时调用：
//   * 逐个 commit 解析 message，其中的 id → 该 commit 的 sha；
//   * 每个 commit 再查关联 PR（GET /repos/{repo}/commits/{sha}/pulls，GITHUB_TOKEN），
//     只认 merged_at 非空、base 是本分支的 PR，解析它的描述；PR 描述里的 id → 该 PR
//     在这次 push 里出现的**最后一个** commit（按 event.commits 顺序）的 sha；
//   * 另按本次合并 SHA 和头提交核对同批间接合入的 PR，按实际合并提交补取反馈。
//   * 同一个 id 在一次 push 里出现多次：取 push 顺序最后的那个 sha（同位次 app 优先）。
//   * main 只处理 distinct 的 commit：正式版后 develop 同步进 main 的那次 push 带的是
//     develop 上早已登记过的提交，不再重登记。develop 处理全部 commit（同仓分支合进来的
//     提交此前推到过别的分支，distinct=false，但在 develop 上是第一次出现）。
// 事件内容只从 $GITHUB_EVENT_PATH 读、PR 描述只从 API 响应读——两者都是外部可控文本，
// 不经过 `${{ }}` 进入任何 shell。
//
// 行格式（不区分大小写，必须在行首，前面只允许空白；可多行、逗号或空格分隔多个 id）：
//   Feedback: <id>[, <id>...]        → scope app（需要新 App 才生效）
//   Feedback-NoApp: <id>[, <id>...]  → scope none（不需要更新 App）
// id 必须匹配 [A-Za-z0-9_-]{8,16}；不合法的忽略并记 ::warning。
//
// 接口：POST <FEEDBACK_API_BASE>/v1/ci/feedback/fixed
//   {"sha": "<40hex>", "ids": [...] (1..50), "scope": "app"|"none"}
//   Authorization: Bearer $FEEDBACK_CI_TOKEN
//   → {"updated": [...], "missing": [...], "unchanged": [...]}（sha+scope 相同的重登记是幂等的）
// 没配 secret → ::notice 后退出；读取不全时不写入，登记不全时退出非零。
//
// 环境：GITHUB_EVENT_NAME / GITHUB_EVENT_PATH / GITHUB_REPOSITORY / GITHUB_API_URL /
//       GITHUB_TOKEN / FEEDBACK_CI_TOKEN / FEEDBACK_API_BASE / PUSH_RANGE_BASE
//
// 用法：
//   node tool/feedback_link.mjs             读事件、查 PR、登记
//   node tool/feedback_link.mjs --dry-run   读事件、查 PR、只打印计划（`PLAN {json}` 每行一条）
//   node tool/feedback_link.mjs --parse     从 stdin 读一段文本，打印解析结果 JSON
// 离线测试：fushi/test/tools/feedback_link_script_test.dart（假 GitHub API + 假反馈服务）。

import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

export const FEEDBACK_ID_RE = /^[A-Za-z0-9_-]{8,16}$/;
const SHA_RE = /^[0-9a-fA-F]{40}$/;
const LINE_RE = /^[ \t]*feedback(-noapp)?[ \t]*:(.*)$/i;
const LINKED_BRANCHES = new Set(['develop', 'main']);
const MAX_IDS_PER_REQUEST = 50;

// push 事件 payload 里 commits 数组的上限（GitHub 文档：最多 20 个）。
const PUSH_EVENT_COMMIT_CAP = 20;

const DEFAULT_API_BASE = 'https://rank.fushi.moe';
const DEFAULT_GITHUB_API = 'https://api.github.com';

/**
 * 解析一段文本里的 Feedback 行。
 * @param {string} text
 * @returns {{app: string[], none: string[], invalid: string[]}}
 */
export function parseFeedbackRefs(text) {
  const app = [];
  const none = [];
  const invalid = [];
  if (typeof text !== 'string') return { app, none, invalid };
  for (const line of text.split(/\r\n|\r|\n/)) {
    const m = LINE_RE.exec(line);
    if (!m) continue;
    const target = m[1] ? none : app;
    for (const token of m[2].split(/[\s,]+/)) {
      if (token === '') continue;
      if (!FEEDBACK_ID_RE.test(token)) {
        invalid.push(token);
        continue;
      }
      if (!target.includes(token)) target.push(token);
    }
  }
  // 同一个 id 既写了 Feedback 又写了 Feedback-NoApp：按需要新 App 算（保守）。
  return { app, none: none.filter((id) => !app.includes(id)), invalid };
}

/**
 * 本次 push 要处理的 commit（按 event.commits 顺序）。不是 develop/main 的 push 返回 null。
 * @returns {{branch: string, commits: {sha: string, message: string}[]} | null}
 */
export function pushCommits(eventName, event) {
  if (eventName !== 'push' || !event) return null;
  const ref = event.ref || '';
  const branch = ref.startsWith('refs/heads/') ? ref.slice('refs/heads/'.length) : '';
  if (!LINKED_BRANCHES.has(branch)) return null;
  const commits = (Array.isArray(event.commits) ? event.commits : [])
    .filter((c) => c && typeof c.id === 'string' && SHA_RE.test(c.id))
    .filter((c) => branch !== 'main' || c.distinct !== false)
    .map((c) => ({ sha: c.id, message: typeof c.message === 'string' ? c.message : '' }));
  return { branch, commits };
}

/**
 * GitHub 的 push 事件 `commits` 最多带 20 个（多出的直接截掉，文档要求改用 compare API 取全）。
 * develop 上一次批量合并常推几十个提交，只读事件会漏登记前面的 Feedback 行（2026-11-27：
 * 一次推 76 个，漏了 4 条）。返回需要经 compare 补全时的 {before, after}，否则 null。
 * main 不补全：main 的 push 是正式版同步，compare 会带出 develop 上早已登记过的全部提交，
 * 而 compare 结果没有 distinct 字段可滤。
 *
 * [rangeBase]：上一次跑完的 run 的头提交（tool/push_range_base.py）。它早于 event.before 时，中间那些
 * push 的 run 排队中被取代、一条都没登记，由这次从它起一并补上。
 * @returns {{before: string, after: string} | null}
 */
export function compareRange(branch, event, rangeBase = '') {
  if (branch !== 'develop' || !event) return null;
  if (SHA_RE.test(rangeBase) && !/^0+$/.test(rangeBase) && rangeBase !== event.before
      && SHA_RE.test(event.after || '')) return { before: rangeBase, after: event.after };
  const n = Array.isArray(event.commits) ? event.commits.length : 0;
  if (n < PUSH_EVENT_COMMIT_CAP && !(event.size > n)) return null;
  const before = typeof event.before === 'string' ? event.before : '';
  const after = typeof event.after === 'string' ? event.after : '';
  if (!SHA_RE.test(before) || !SHA_RE.test(after) || /^0+$/.test(before)) return null;
  return { before, after };
}

/**
 * 纯函数：commit 列表 + 每个 commit 的关联 PR → 登记计划。
 * @param {{sha: string, message: string}[]} commits  push 顺序
 * @param {Map<string, {number: number, body: string}[]>} prsBySha  已按 merged/base 过滤
 */
export function planLinks(commits, prsBySha) {
  const invalid = [];
  // id → {order, sha, scope}；order 越大越晚，同 order 下 app 压过 none。
  const latest = new Map();
  const record = (refs, order, sha) => {
    invalid.push(...refs.invalid);
    for (const [scope, ids] of [['app', refs.app], ['none', refs.none]]) {
      for (const id of ids) {
        const prev = latest.get(id);
        if (
          !prev ||
          order > prev.order ||
          (order === prev.order && scope === 'app' && prev.scope === 'none')
        ) {
          latest.set(id, { order, sha, scope });
        }
      }
    }
  };

  // PR 编号 → {body, lastIndex}
  const prs = new Map();
  commits.forEach((c, i) => {
    for (const pr of prsBySha.get(c.sha) || []) {
      prs.set(pr.number, { body: pr.body || '', lastIndex: i });
    }
  });

  commits.forEach((c, i) => record(parseFeedbackRefs(c.message), i, c.sha));
  for (const { body, lastIndex } of prs.values()) {
    record(parseFeedbackRefs(body), lastIndex, commits[lastIndex].sha);
  }

  // 按 (sha, scope) 归组，组的顺序跟 push 顺序走，组内 id 按出现顺序。
  const groups = new Map();
  const sorted = [...latest.entries()].sort((a, b) => a[1].order - b[1].order);
  for (const [id, { sha, scope }] of sorted) {
    const key = `${sha} ${scope}`;
    if (!groups.has(key)) groups.set(key, { sha, scope, ids: [] });
    groups.get(key).ids.push(id);
  }
  const plans = [];
  for (const g of groups.values()) {
    for (let i = 0; i < g.ids.length; i += MAX_IDS_PER_REQUEST) {
      plans.push({ sha: g.sha, scope: g.scope, ids: g.ids.slice(i, i + MAX_IDS_PER_REQUEST) });
    }
  }
  return { plans, invalid };
}

// 外部可控文本进日志前收窄字符集，免得拼出 workflow command。
function safe(text) {
  return String(text).slice(0, 32).replace(/[^A-Za-z0-9_.<>-]/g, '?');
}

const warn = (msg) => console.log(`::warning title=Feedback link::${msg}`);
const notice = (msg) => console.log(`::notice title=Feedback link::${msg}`);

function githubClient() {
  const api = (process.env.GITHUB_API_URL || DEFAULT_GITHUB_API).replace(/\/+$/, '');
  const repo = process.env.GITHUB_REPOSITORY || '';
  const token = process.env.GITHUB_TOKEN || '';
  if (!/^[\w.-]+\/[\w.-]+$/.test(repo)) throw new Error('Invalid repository');
  const headers = {
    Accept: 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
  };
  if (token) headers.Authorization = `Bearer ${token}`;
  return async (path, page, query = {}) => {
    const params = new URLSearchParams({ ...query, per_page: '100', page: String(page) });
    const url = `${api}/repos/${repo}/${path}?${params}`;
    const res = await fetch(url, { headers, signal: AbortSignal.timeout(20000) });
    if (!res.ok) {
      warn(`GitHub ${path} page ${page} returned HTTP ${res.status}.`);
      throw new Error('GitHub API failed');
    }
    // 只使用下一页是否存在，不向响应中提供的 URL 转发 token。
    return { body: await res.json(), next: /rel="next"/.test(res.headers.get('link') || '') };
  };
}

async function mergedPrsFor(github, sha, branch) {
  const results = [];
  const seen = new Set();
  for (let page = 1; ; page++) {
    const { body, next } = await github(`commits/${sha}/pulls`, page);
    if (!Array.isArray(body) || (next && !body.length)) throw new Error('Invalid PR page');
    for (const pr of body) {
      if (!Number.isSafeInteger(pr?.number) || seen.has(pr.number)
          || !(pr.merged_at === null || typeof pr.merged_at === 'string')
          || typeof pr.base?.ref !== 'string'
          || !(pr.body === null || typeof pr.body === 'string')) throw new Error('Invalid PR');
      seen.add(pr.number);
      if (pr.merged_at && pr.base.ref === branch) {
        results.push({
          number: pr.number, body: pr.body || '',
          mergeSha: pr.merge_commit_sha, mergedAt: pr.merged_at,
        });
      }
    }
    if (!next) return results;
  }
}

// 对已进默认分支的提交，commits/{sha}/pulls 只保证返回把它带进来的 PR。
// 连同外层一起合入的内层 PR 也可能有独立反馈。按外层合并时刻限定分页窗口，
// 只采纳同一目标分支、同一合并提交且头提交也确实在本次 push 内的已合并 PR。
export async function includeStackedPrs(github, branch, prsBySha) {
  if (prsBySha.size < 2) return;
  const anchors = new Map();
  const known = new Set();
  for (const prs of prsBySha.values()) {
    for (const pr of prs) {
      known.add(pr.number);
      if (!prsBySha.has(pr.mergeSha)) continue;
      const time = Date.parse(pr.mergedAt);
      if (!Number.isFinite(time)) throw new Error('Invalid merge timestamp');
      anchors.set(pr.mergeSha, time);
    }
  }
  if (!anchors.size) return;
  const oldest = Math.min(...anchors.values());
  const seen = new Set();
  for (let page = 1; ; page++) {
    const { body, next } = await github('pulls', page, {
      state: 'closed', base: branch, sort: 'updated', direction: 'desc',
    });
    if (!Array.isArray(body) || (next && !body.length)) throw new Error('Invalid closed PR page');
    let last;
    for (const pr of body) {
      last = Date.parse(pr?.updated_at);
      if (!Number.isSafeInteger(pr?.number) || !Number.isFinite(last) || seen.has(pr.number)) {
        throw new Error('Inconsistent closed PR page');
      }
      seen.add(pr.number);
      if (known.has(pr.number) || !pr.merged_at || pr.base?.ref !== branch
          || !anchors.has(pr.merge_commit_sha) || !prsBySha.has(pr.head?.sha)) continue;
      if (!(pr.body === null || typeof pr.body === 'string')) throw new Error('Invalid merged PR body');
      prsBySha.get(pr.merge_commit_sha).push({ number: pr.number, body: pr.body || '' });
    }
    if (!next || last < oldest) return;
  }
}

async function compareCommits(github, range, event) {
  const commits = new Map();
  let total;
  for (let page = 1; ; page++) {
    const { body, next } = await github(`compare/${range.before}...${range.after}`, page);
    total ??= body.total_commits;
    if (!Number.isSafeInteger(total) || total < event.commits.length || total !== body.total_commits
        || !Array.isArray(body.commits) || !body.commits.length) throw new Error('Invalid compare page');
    for (const c of body.commits) {
      if (!SHA_RE.test(c?.sha) || commits.has(c.sha) || typeof c.commit?.message !== 'string') {
        throw new Error('Invalid compare commit');
      }
      commits.set(c.sha, { sha: c.sha, message: c.commit.message });
    }
    if (commits.size === total && !next) break;
    if (commits.size >= total || body.commits.length < 100 && !next) throw new Error('Incomplete compare');
  }
  if (event.commits.some((c) => !commits.has(c.id)) || total < event.size) throw new Error('Inconsistent compare');
  return [...commits.values()];
}

// 每个 id 必须恰好出现在 updated / unchanged 之一；HTTP 200 不能证明整批成功。
export function confirmed(plan, body) {
  if (![body?.updated, body?.unchanged, body?.missing].every(Array.isArray) || body.missing.length) return false;
  const remaining = new Set(plan.ids);
  for (const id of [...body.updated, ...body.unchanged]) {
    if (!remaining.delete(id)) return false;
  }
  return remaining.size === 0;
}

async function postFixed(apiBase, token, plan) {
  const res = await fetch(`${apiBase}/v1/ci/feedback/fixed`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: JSON.stringify(plan),
    signal: AbortSignal.timeout(20000),
  });
  if (!res.ok) {
    warn(`POST fixed for ${plan.sha.slice(0, 7)} (${plan.scope}) returned HTTP ${res.status}.`);
    return false;
  }
  const body = await res.json();
  if (!confirmed(plan, body)) return false;
  console.log(
    `Linked ${plan.sha.slice(0, 7)} (${plan.scope}): updated [${body.updated.join(', ')}], ` +
      `unchanged [${body.unchanged.join(', ')}]`,
  );
  return true;
}

async function main(argv) {
  if (argv.includes('--parse')) {
    console.log(JSON.stringify(parseFeedbackRefs(readFileSync(0, 'utf8'))));
    return;
  }
  const dryRun = argv.includes('--dry-run');
  const eventPath = process.env.GITHUB_EVENT_PATH || '';
  if (!eventPath) {
    warn('GITHUB_EVENT_PATH is not set; nothing to do.');
    throw new Error('Missing event');
  }
  const event = JSON.parse(readFileSync(eventPath, 'utf8'));
  const push = pushCommits(process.env.GITHUB_EVENT_NAME || '', event);
  if (push && !event.deleted && (!Array.isArray(event.commits)
      || event.commits.some((c) => !SHA_RE.test(c?.id) || typeof c.message !== 'string'))) {
    throw new Error('Malformed push');
  }
  if (!push || event.deleted) {
    console.log('Not a push to develop/main with new commits; nothing to do.');
    return;
  }
  const token = process.env.FEEDBACK_CI_TOKEN || '';
  if (!dryRun && !token) {
    notice('FEEDBACK_CI_TOKEN is not configured; skipping.');
    return;
  }
  const github = githubClient();
  const range = compareRange(push.branch, event, process.env.PUSH_RANGE_BASE);
  if (range) {
    try {
      push.commits = await compareCommits(github, range, event);
    } catch (e) {
      warn('Incomplete compare results; refusing to register a partial push.');
      throw e;
    }
  } else if (event.size > event.commits.length ||
      (push.branch === 'develop' && event.commits.length >= PUSH_EVENT_COMMIT_CAP && !/^0+$/.test(event.before))) {
    warn('Incomplete push; cannot reconstruct the range safely.');
    throw new Error('Incomplete push');
  }
  const prsBySha = new Map();
  for (const c of push.commits) {
    try {
      prsBySha.set(c.sha, await mergedPrsFor(github, c.sha, push.branch));
    } catch (e) {
      warn(`Incomplete PR lookup for ${c.sha.slice(0, 7)}; no writes attempted.`);
      throw e;
    }
  }

  await includeStackedPrs(github, push.branch, prsBySha);
  const { plans, invalid } = planLinks(push.commits, prsBySha);
  if (invalid.length > 0) {
    warn(`ignored ${invalid.length} malformed feedback id(s): ${invalid.slice(0, 5).map(safe).join(' ')}`);
  }
  for (const plan of plans) console.log(`PLAN ${JSON.stringify(plan)}`);
  if (plans.length === 0) {
    console.log('No Feedback: lines found.');
    return;
  }
  if (dryRun) return;
  const apiBase = (process.env.FEEDBACK_API_BASE || DEFAULT_API_BASE).replace(/\/+$/, '');
  let failed = 0;
  for (const plan of plans) {
    try {
      if (await postFixed(apiBase, token, plan)) continue;
    } catch (e) {
      warn(`POST failed: ${safe(e?.name)}`);
    }
    failed++;
    warn(`Unconfirmed batch ${plan.sha.slice(0, 7)} (${plan.scope}): ${plan.ids.join(', ')}`);
  }
  if (failed) throw new Error('Unconfirmed feedback links');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main(process.argv.slice(2))
    .catch((e) => {
      console.log(`::error title=Feedback link::Incomplete feedback registration (${safe(e?.name)}). Check warnings before rerunning.`);
      process.exitCode = 1;
    });
}
