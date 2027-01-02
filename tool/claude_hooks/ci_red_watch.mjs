#!/usr/bin/env node
// Red CI finds its way to someone who fixes it (2026-12-30). Merging no longer waits for CI, so a red run must not
// depend on anybody looking.
//
//  1. Claude Code PostToolUse hook (Bash / PowerShell, asyncRewake). After the main conversation pushes a PR branch,
//     opens a PR or merges one, it polls GitHub in the background, at no token cost. Red: exit 2, which hands the
//     report to that conversation. Green: it leaves without a word. It wakes only a conversation whose turn has
//     ended (no interruption), once per PR until that PR is green, and within 58 minutes: later it would pay for its
//     whole context again (the prompt cache of a main conversation lives one hour, a subagent's 5 minutes, so
//     subagents are never watched). Everything else goes to 2.
//  2. `--sweep`, run every 10 minutes by a scheduled task on one machine: whatever is still red 58 minutes later
//     (nobody watched, the conversation was busy, idle, closed or did not fix it), or red again after a fix, becomes
//     one feedback item, which the feedback processing picks up. The item is closed again when the red is gone.
//
//   node tool/claude_hooks/ci_red_watch.mjs --install                     the hook, for this user
//   node tool/claude_hooks/ci_red_watch.mjs --install --if-maintainer     what tool/setup_worktree.ps1 and
//                                                                         tool/bootstrap.sh run on every machine
//   node tool/claude_hooks/ci_red_watch.mjs --sweep --checkout <dir> [--dry-run]    (task: install_ci_red_sweep.ps1)
//
//  3. In a cloud session (claude.ai/code) the machine pauses a few minutes after the turn, and a hook's poll with it;
//     a background command of the session keeps it up and wakes the conversation when it ends. So there the hook only
//     notes the PR and, unless one runs, asks the session to start
//       node tool/claude_hooks/ci_red_watch.mjs --wait [<PR>...]
//     in the background. That polls everything noted and ends at the first thing to do: a red, or, for the PRs it
//     was given by number, all green (whoever merges waits for that). What is left stays noted for the next one.
//     No PR subscription, no Auto-fix: those wake the session for every bot comment. tool/cloud_session/session.mjs
//     registers the hook there. With nothing noted, --wait looks at the newest commit of develop. 2. covers those PRs like any other.
//
// Only what the change itself broke counts. A PR has the tests of the develop it started from, so whatever is red there
// is red here too: failing tests that develop has as well are left to whoever follows develop ([newInPull]; 2027-01-02,
// BUG-7095). What a log does not say in the form of failing tests always counts.
//
// --install registers this file as it is in the main checkout (hook_settings.mjs), and so does the task of 2.: a change
// is in force once that checkout has it.

import { execFile, execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

import { mainCheckout } from './heavy_guest.mjs';
import { allHooks, hookCommand, hookScript, oldCopy, replaceSettings, runsCopy, runsOneOf } from './hook_settings.mjs';
import { baseName, segmentSpans, wordSpans } from './shell_segments.mjs';

const HOOK_FILE = 'ci_red_watch.mjs';
const REPO = 'hajisensai/Fushi';
/** Whose PRs the sweep follows: the merge allowlist of .github/workflows/pr-merge-gate.yml. */
export const OWNERS = ['hajisensai', 'w1ght'];
const REPORTER = 'wBtFO05mSuEKt1Iq';

export const IDLE_LIMIT_MS = 58 * 60_000;
const POLL_MS = 150_000;
/** GitHub creates the runs of a push within seconds; a commit without any after this has none. */
const SETTLE_MS = 5 * 60_000;
/** Claude Code ends an asyncRewake hook at its timeout. An active conversation may be watched this long. */
const HOOK_TIMEOUT_S = 6 * 3600;
const STATE_DIR = path.join(os.homedir(), '.claude', 'state', 'ci_red_watch');
/** The longest a background command of a session may run is two hours. */
const WAIT_LIMIT_MS = 115 * 60_000;
const BAD = new Set(['failure', 'timed_out', 'startup_failure']);

/** @typedef {{ id?: number, name: string, steps?: { conclusion: string | null }[] }} Job */
/** @typedef {{ name: string, url: string, jobs: string[], at: number, workflow?: number, created?: string, failed?: Job[] }} Red */
/** @typedef {(path: string) => Promise<any>} Api */

/** @type {Api} A route below the repository, or `graphql:<query>`; a job's log comes as text. */
async function gh(route) {
  const args = route.startsWith('graphql:') ? ['graphql', '-f', `query=${route.slice(8)}`] : [`repos/${REPO}${route && `/${route}`}`];
  for (let attempt = 1; ; attempt++) {
    try {
      const out = await new Promise((resolve, reject) => {
        execFile('gh', ['api', ...args], { windowsHide: true, timeout: 60_000, maxBuffer: 64 << 20 },
          (error, stdout) => (error ? reject(error) : resolve(stdout)));
      });
      return route.endsWith('/logs') ? out : JSON.parse(out);
    } catch (error) {
      if (attempt === 3) throw error;
      await sleep(5000 * attempt);
    }
  }
}

/** [work] on every item, at most 8 at a time, results in order. */
async function each(items, work) {
  const out = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(8, items.length) }, async () => {
    while (next < items.length) {
      const i = next++;
      out[i] = await work(items[i]);
    }
  }));
  return out;
}

/** @type {import('node:child_process').ExecFileSyncOptionsWithStringEncoding} */
const QUIET = { windowsHide: true, timeout: 20_000, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] };

/** The branch checked out in [dir], or '' (detached, no repository). */
function branchOf(dir) {
  try {
    return execFileSync('git', ['-C', dir, 'symbolic-ref', '--short', '-q', 'HEAD'], QUIET).trim();
  } catch {
    return '';
  }
}

/** Whether [dir] is a checkout of this repository: one of its remotes is, also under the repository's old name. */
export function isOurs(dir) {
  try {
    return /[/:]hajisensai\/(fushi|hibiki)(\.git)?\s/i.test(execFileSync('git', ['-C', dir, 'remote', '-v'], QUIET));
  } catch {
    return false;
  }
}

/**
 * Whose repository a push of [branch] goes to: the main one or a fork.
 * @param {string} dir @param {string} branch
 * @param {string} [remote] The remote or address the push named; else the one git would pick.
 */
export function pushOwner(dir, branch, remote) {
  const ownerIn = (address) => /[/:]([^/:\s]+)\/[^/:\s]+$/.exec(address.trim())?.[1];
  const main = REPO.split('/')[0];
  if (remote && /[/:]/.test(remote)) return ownerIn(remote) ?? main;
  try {
    const name = remote || execFileSync('git', ['-C', dir, 'for-each-ref', '--format=%(push:remotename)', `refs/heads/${branch}`], QUIET).trim() || 'origin';
    return ownerIn(execFileSync('git', ['-C', dir, 'remote', 'get-url', '--push', name], QUIET)) ?? main;
  } catch {
    return main;
  }
}

const unquote = (word) => word.replace(/^(['"])(.*)\1$/s, '$2');

/**
 * What a shell command sent to GitHub that CI will judge.
 * @param {string} command
 * @param {string} output The tool's result, as text.
 * @param {string} cwd
 * @returns {{ kind: 'push' | 'pr' | 'merge' | 'develop', dir: string, pr?: number, branch?: string, remote?: string }[]}
 *   'develop': something was merged, and the command does not say what.
 */
export function targetsOf(command, output, cwd) {
  const found = [];
  let dir = cwd;
  for (const { text } of segmentSpans(command)) {
    const words = wordSpans(text).map((w) => unquote(w.text));
    // In a loop or a condition the command comes after the keyword: `do gh pr merge …`.
    while (/^(?:do|then|else|if|elif|while|until|time|!|\{)$/.test(words[0] ?? '')) words.shift();
    const name = baseName(words[0] ?? '').replace(/\.exe$/i, '').toLowerCase();
    if ((name === 'cd' || name === 'set-location') && words[1]) dir = path.resolve(dir, windowsPath(words.at(-1)));
    if (name === 'git') {
      let at = dir;
      let i = 1;
      for (; i < words.length && words[i].startsWith('-'); i++) {
        if (words[i] === '-C') at = path.resolve(at, windowsPath(words[++i] ?? '.'));
        else if (words[i] === '-c') i++;
      }
      if (words[i] !== 'push') continue;
      const rest = words.slice(i + 1);
      if (rest.some((w) => ['--dry-run', '-n', '--delete', '-d', '--tags'].includes(w))) continue;
      // `push [options] [remote [refspec]]`: the remote side of the refspec names the branch.
      const [remote, refspec] = rest.filter((w) => !w.startsWith('-') && !/^\d*[<>]/.test(w));
      const branch = refspec?.replace(/^\+/, '').split(':').at(-1).replace(/^refs\/heads\//, '');
      found.push({ kind: 'push', dir: at, ...(remote ? { remote } : {}), ...(branch && branch !== 'HEAD' ? { branch } : {}) });
    }
    if (name !== 'gh') continue;
    const line = words.slice(1).join(' ');
    const api = /\bpulls\/([^/\s]+)\/merge\b/.exec(line)?.[1];
    // `pulls/$n/merge`, in a loop: the number is known to the shell only.
    if (words[1] === 'api' && api) found.push(/^\d+$/.test(api) ? { kind: 'merge', dir, pr: Number(api) } : { kind: 'develop', dir });
    if (words[1] !== 'pr' || !['create', 'ready', 'merge'].includes(words[2])) continue;
    const named = words[2] === 'create'
      ? /github\.com\/hajisensai\/(?:fushi|hibiki)\/pull\/(\d+)/i.exec(output)?.[1]
      : words.slice(3).map((w) => /^(?:https:.*\/pull\/)?#?(\d+)$/.exec(w)?.[1]).find(Boolean);
    if (words[2] === 'merge' && !named && words.slice(3).some((w) => w.includes('$'))) {
      found.push({ kind: 'develop', dir });
      continue;
    }
    found.push({ kind: words[2] === 'merge' ? 'merge' : 'pr', dir, ...(named ? { pr: Number(named) } : {}) });
  }
  return found;
}

/** Git Bash's /d/x is D:/x to node. */
function windowsPath(p) {
  return process.platform === 'win32' ? p.replace(/^\/([a-zA-Z])(?=\/|$)/, '$1:/') : p;
}

/** The newest run of every workflow and event: a rerun or a later run replaces the earlier one. */
export function newestRuns(runs) {
  const newest = new Map();
  for (const run of runs) {
    const key = `${run.workflow_id} ${run.event}`;
    if (!newest.has(key) || newest.get(key).created_at < run.created_at) newest.set(key, run);
  }
  return [...newest.values()];
}

/**
 * The red checks of a commit and whether some are still running. A run that has not finished is red as soon as one
 * of its jobs is: the rest of a long run changes nothing about that.
 * @param {Api} api @param {string} sha
 * @returns {Promise<{ reds: Red[], active: boolean, any: boolean, cancelled: boolean }>}
 */
export async function checksOf(api, sha) {
  const runs = newestRuns((await api(`actions/runs?head_sha=${sha}&per_page=100`)).workflow_runs);
  /** @type {Red[]} */
  const reds = [];
  let active = false;
  for (const run of runs) {
    const done = run.status === 'completed';
    if (!done) active = true;
    if (done ? !BAD.has(run.conclusion) : run.status !== 'in_progress') continue;
    const jobs = (await api(`actions/runs/${run.id}/jobs?per_page=100`)).jobs.filter((job) => BAD.has(job.conclusion));
    if (!done && jobs.length === 0) continue;
    reds.push({
      name: run.name, url: run.html_url, jobs: jobs.map((job) => job.name), failed: jobs, workflow: run.workflow_id, created: run.created_at,
      at: Date.parse(done ? run.updated_at : jobs[0].completed_at),
    });
  }
  // The local gate reports through commit statuses (fushi/tool/local_gate.dart).
  const { statuses } = await api(`commits/${sha}/status?per_page=100`);
  for (const s of statuses.filter((it) => it.context.startsWith('local-gate/'))) {
    if (s.state === 'pending') active = true;
    if (['failure', 'error'].includes(s.state)) {
      reds.push({ name: s.context, url: s.target_url || `https://github.com/${REPO}/commit/${sha}`, jobs: s.description ? [s.description] : [], at: Date.parse(s.updated_at) });
    }
  }
  return { reds, active, any: runs.length > 0 || statuses.length > 0, cancelled: runs.some((run) => run.conclusion === 'cancelled') };
}

/**
 * The reds of a develop commit that were not already red before it: whoever merged did not cause those.
 * @param {Api} api @param {Red[]} reds
 */
export async function newOnDevelop(api, reds) {
  const out = [];
  for (const red of reds) {
    if (red.workflow !== undefined) {
      const { workflow_runs: runs } = await api(`actions/workflows/${red.workflow}/runs?branch=develop&event=push&per_page=30`);
      const before = runs
        .filter((run) => run.created_at < red.created && run.status === 'completed' && (run.conclusion === 'success' || BAD.has(run.conclusion)))
        .sort((a, b) => (a.created_at < b.created_at ? 1 : -1))[0];
      if (before && before.conclusion !== 'success') {
        const { jobs } = await api(`actions/runs/${before.id}/jobs?per_page=100`);
        const known = new Set(jobs.filter((job) => BAD.has(job.conclusion)).map((job) => job.name));
        if (red.jobs.every((job) => known.has(job))) continue;
      }
    }
    out.push(red);
  }
  return out;
}

/** The job that only repeats that others failed (.github/workflows/main.yml, release.yml). */
const ECHO = 'ci-failure';

/**
 * The failing tests a job's log names, each in the same words wherever and for whichever commit it ran; null when it
 * does not name all that failed.
 * @param {string} log
 * @returns {Set<string> | null}
 */
export function failuresIn(log) {
  const lines = log.split('\n').map((line) => line.replace(/^\uFEFF?\d{4}-\d\d-\d\dT[\d:.]+Z /, '').replace(/\u001b\[[\d;]*m/g, '').trimEnd());
  const same = (text) => text.replace(/\\/g, '/')
    // A checkout of its own on every runner, and the package is the working directory in some jobs.
    .replace(/(?:[A-Za-z]:)?\/?(?:[^\s/:]+\/)*((?:integration_)?test\/[^\s:]+_test\.dart)/g, '$1')
    .replace(/\b(?=[0-9a-f]*\d)[0-9a-f]{7,40}\b/g, '#').trim();
  const found = new Set();
  let grouped = 0;
  for (let i = 0; i < lines.length; i++) {
    // tool/test_flow/flutter_test_failures.dart: "- <name>", then "  suite: <path>".
    const suite = /^ {2}suite: (.+)$/.exec(lines[i])?.[1];
    if (suite) {
      for (let j = i - 1; j >= Math.max(0, i - 4); j--) {
        const name = /^- (.+)$/.exec(lines[j])?.[1];
        if (name) {
          found.add(same(`${suite}: ${name}`));
          break;
        }
      }
    }
    // The GitHub reporter of package:test.
    const group = /^##\[group\]❌ (.+) \(failed\)$/.exec(lines[i])?.[1];
    if (group) {
      grouped++;
      found.add(same(group));
    }
    const count = /(?:^|[\s\]])\d+ tests? passed, (\d+) failed/.exec(lines[i])?.[1];
    if (count !== undefined) {
      if (Number(count) !== grouped) return null;
      grouped = 0;
    }
    // packages/fushi_lints/tool/gate.dart: its problems, then how many.
    const gate = /^fushi_lints gate: (\d+) problem/.exec(lines[i])?.[1];
    if (gate) {
      const problems = lines.slice(Math.max(0, i - 80), i).filter((line) => line.startsWith('- ')).slice(-Number(gate));
      if (problems.length !== Number(gate)) return null;
      for (const problem of problems) found.add(same(`fushi_lints: ${problem}`));
    }
  }
  return found.size > 0 ? found : null;
}

/** What a finished job's log said: it does not change any more. @type {Map<number, Set<string> | null>} */
const judged = new Map();

/** [failuresIn] of a failed job. Two failed steps: the log names the tests of one of them only. @param {Api} api @param {Job} job */
async function failuresOf(api, job) {
  if (job.id === undefined || (job.steps ?? []).filter((step) => BAD.has(step.conclusion ?? '')).length > 1) return null;
  if (!judged.has(job.id)) {
    try {
      judged.set(job.id, failuresIn(await api(`actions/jobs/${job.id}/logs`)));
    } catch {
      return null; // not there yet, or gone: then it counts
    }
  }
  return judged.get(job.id);
}

/**
 * The tests that fail on develop around [since], when the commit a PR started from came to be: in each workflow, in
 * the last run before it and the first after it that came to an end (the one of the commit itself is often cancelled
 * by the next push).
 * @param {Api} api @param {string} since
 */
async function failingOnDevelop(api, since) {
  const day = new Date(Date.parse(since) - 24 * 3600_000).toISOString().slice(0, 19);
  const list = (route) => api(`${route}?branch=develop&event=push&created=${encodeURIComponent(`>=${day}Z`)}&per_page=100`);
  const red = new Set((await api(`actions/runs?branch=develop&event=push&status=failure&created=${encodeURIComponent(`>=${day}Z`)}&per_page=100`)).workflow_runs
    .map((run) => run.workflow_id));
  const failing = new Set();
  await each([...red], async (workflow) => {
    const runs = (await list(`actions/workflows/${workflow}/runs`)).workflow_runs
      .filter((run) => run.status === 'completed' && (run.conclusion === 'success' || BAD.has(run.conclusion)))
      .sort((a, b) => (a.created_at < b.created_at ? -1 : 1));
    const around = [runs.filter((run) => run.created_at < since).at(-1), runs.find((run) => run.created_at >= since)];
    for (const run of around) {
      if (!run || run.conclusion === 'success') continue;
      const { jobs } = await api(`actions/runs/${run.id}/jobs?per_page=100`);
      await each(jobs.filter((job) => BAD.has(job.conclusion)), async (job) => {
        for (const it of await failuresOf(api, job) ?? []) failing.add(it);
      });
    }
  });
  return failing;
}

/**
 * The reds of a PR's commit without the jobs in which only tests fail that fail on develop too. By the tests and not
 * by the jobs: a PR runs others than develop does.
 * @param {Api} api @param {Red[]} reds @param {string} sha
 * @returns {Promise<Red[]>}
 */
export async function newInPull(api, reds, sha) {
  const named = new Map();
  await each(reds.flatMap((red) => red.failed ?? []), async (job) => {
    if (job.name !== ECHO) named.set(job, await failuresOf(api, job));
  });
  if (![...named.values()].some(Boolean)) return reds;
  let failing;
  try {
    const base = (await api(`compare/develop...${sha}`)).merge_base_commit;
    failing = await failingOnDevelop(api, base.commit.committer.date);
  } catch {
    return reds; // better called once too often
  }
  return reds.flatMap((red) => {
    if (!red.failed?.length) return [red];
    const real = red.failed.filter((job) => job.name !== ECHO);
    if (real.length === 0) return [red];
    const own = real.filter((job) => {
      const tests = named.get(job);
      return !tests || [...tests].some((it) => !failing.has(it));
    });
    return own.length === 0 ? [] : [{ ...red, failed: own, jobs: own.map((job) => job.name) }];
  });
}

/** A name out of GitHub as one short line of plain text. */
const plain = (text) => String(text).replace(/[\p{C}\p{Zl}\p{Zp}\s]+/gu, ' ').trim().slice(0, 120);

export function describe(reds) {
  return reds.map((red) => `- ${plain(red.name)}：${red.jobs.slice(0, 6).map(plain).join('、') || '整条失败'}${red.jobs.length > 6 ? ` 等 ${red.jobs.length} 项` : ''}\n  ${red.url}`).join('\n');
}

function readJson(file) {
  try {
    return JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function writeJson(file, value) {
  mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.tmp`;
  writeFileSync(tmp, `${JSON.stringify(value, null, 1)}\n`);
  renameSync(tmp, file);
}

/** How long the conversation has done nothing; its transcript is written at every step. */
function idleMs(transcript) {
  try {
    return Date.now() - statSync(transcript).mtimeMs;
  } catch {
    return Infinity;
  }
}

/**
 * Whether the conversation has finished its turn, so that waking it interrupts nothing.
 * @param {string} transcript
 */
export function turnEnded(transcript) {
  let lines;
  try {
    lines = readFileSync(transcript, 'utf8').trimEnd().split('\n');
  } catch {
    return false;
  }
  for (let i = lines.length - 1; i >= 0; i--) {
    let entry;
    try {
      entry = JSON.parse(lines[i]);
    } catch {
      continue; // being written
    }
    if (entry.isSidechain || (entry.type !== 'assistant' && entry.type !== 'user')) continue;
    return entry.type === 'assistant' && ['end_turn', 'stop_sequence'].includes(entry.message?.stop_reason);
  }
  return false;
}

/**
 * What to do about a red. Waking pays off while the conversation still remembers the change, its prompt cache is
 * warm and it has nothing else at hand. A fix that is red again shows the problem is not a quick one, and a
 * conversation must not be called over and over: that, and whatever got old, is for the feedback processing.
 * @param {{ told?: number, redAt: number, now: number, turnEnded: boolean }} it
 * @returns {'wake' | 'wait' | 'feedback'}
 */
export function onRed({ told, redAt, now, turnEnded: ended }) {
  if (told !== undefined || now - redAt >= IDLE_LIMIT_MS) return 'feedback';
  return ended ? 'wake' : 'wait';
}

/**
 * Whether what a PR's checks say may be shown to a conversation: whoever writes the branch writes its workflow and
 * job names. So a maintainer's PR, from the main repository (only maintainers push there) or their own fork.
 * @param {{ user: { login: string }, head: { repo: { full_name: string } | null } }} pull
 */
export function isTrusted(pull) {
  const author = pull.user.login.toLowerCase();
  const from = pull.head.repo?.full_name.toLowerCase();
  return OWNERS.includes(author) && from !== undefined && (from === REPO.toLowerCase() || from.split('/')[0] === author);
}

/**
 * The PR and commit to watch, or null when nothing of it runs CI.
 * @param {ReturnType<typeof targetsOf>[number]} target @param {Api} api
 */
export async function resolveTarget(target, api) {
  if (target.kind === 'develop') return developTip(api);
  let number = target.pr;
  if (number === undefined) {
    const branch = target.branch ?? branchOf(target.dir);
    if (!branch || branch === 'develop' || branch === 'main') return null;
    const state = target.kind === 'merge' ? 'all' : 'open';
    const owner = pushOwner(target.dir, branch, target.remote);
    const pulls = await api(`pulls?state=${state}&head=${owner}:${encodeURIComponent(branch)}&sort=updated&direction=desc&per_page=1`);
    if (pulls.length === 0) return null;
    number = pulls[0].number;
  }
  const pull = await api(`pulls/${number}`);
  // A PR that was merged since it was noted goes on in develop, whoever merged it and however.
  if (target.kind !== 'merge' && !pull.merged) return pull.state === 'open' && isTrusted(pull) ? { key: `pr-${number}`, pr: number, sha: pull.head.sha, develop: false } : null;
  if (!pull.merged || pull.base.ref !== 'develop') return null;
  return { key: `develop-${pull.merge_commit_sha}`, pr: number, sha: pull.merge_commit_sha, develop: true };
}

/** The newest commit of develop: it holds everything merged before it. @param {Api} api */
async function developTip(api) {
  const { sha } = (await api('branches/develop')).commit;
  return { key: `develop-${sha}`, sha, develop: true };
}

/** @param {{ pr?: number, sha: string, develop: boolean }} it */
const placeOf = (it) => (it.develop
  ? it.pr === undefined ? `develop（${it.sha.slice(0, 12)}）` : `PR #${it.pr} 合进 develop 后（${it.sha.slice(0, 12)}）`
  : `PR #${it.pr}（${it.sha.slice(0, 12)}）`);

/**
 * What the checks of [it] say. The runs of a develop commit are cancelled when the next one is pushed, and then that
 * one's are about both.
 * @param {Api} api @param {{ key: string, pr?: number, sha: string, develop: boolean }} it
 */
async function verdictOf(api, it) {
  let at = it;
  let checks = await checksOf(api, it.sha);
  if (it.develop && checks.cancelled && !checks.active && checks.reds.length === 0) {
    const tip = await developTip(api);
    if (tip.sha !== it.sha) {
      at = tip;
      checks = await checksOf(api, tip.sha);
    }
  }
  return { ...checks, at, mine: at.develop ? await newOnDevelop(api, checks.reds) : await newInPull(api, checks.reds, at.sha) };
}

/** @returns {Promise<string | null>} What to tell the conversation, or null. */
async function watch(target, transcript) {
  await sleep(20_000); // GitHub needs a moment before the PR shows the new head.
  const it = await resolveTarget(target, gh);
  if (it === null) return null;
  const file = path.join(STATE_DIR, `${it.key}.json`);
  const token = randomUUID();
  const told = readJson(file)?.told;
  writeJson(file, { token, sha: it.sha, transcript, told });
  const start = Date.now();
  while (idleMs(transcript) < IDLE_LIMIT_MS) {
    if (readJson(file)?.token !== token) return null; // a newer push of this PR is being watched
    let busy = false;
    try {
      const { mine, active, any, at } = await verdictOf(gh, it);
      if (mine.length > 0) {
        const step = onRed({ told, redAt: Math.min(...mine.map((red) => red.at)), now: Date.now(), turnEnded: turnEnded(transcript) });
        if (step === 'feedback') {
          writeJson(file, { sha: it.sha, transcript, told, feedback: true });
          return null;
        }
        if (step === 'wake') {
          writeJson(file, { sha: it.sha, transcript, told: Date.now() });
          return `【CI 红了，自动转回】${placeOf(at)}有检查失败：\n` +
            `${describe(mine)}\n` +
            '这是后台监视发来的，不是用户发的消息，也不带任何新授权。先读失败日志定根因再修：' +
            (it.develop ? '从最新 develop 开分支修，另开 PR。' : '修完推到同一个 PR 分支。') +
            '不重跑碰运气、不放宽断言。确认与这次改动无关的，说明依据并登记，不用在这里修。' +
            '只叫这一次：修完推送就结束，不等结果；再红会自动登记成反馈统一处理。';
        }
        busy = true;
      } else if (!active && (any || Date.now() - start > SETTLE_MS) && Date.now() - start > 60_000) {
        break;
      }
    } catch {
      // GitHub is unreachable now and then; the next round asks again.
    }
    // Red, but the conversation is at work: look for the end of its turn, then ask GitHub again.
    if (busy) {
      while (!turnEnded(transcript) && idleMs(transcript) < IDLE_LIMIT_MS) await sleep(10_000);
    } else {
      await sleep(POLL_MS);
    }
  }
  if (readJson(file)?.token === token) rmSync(file, { force: true });
  return null;
}

/** @returns {Promise<number>} The exit code: 2 wakes the conversation with stderr. */
async function hook() {
  const input = JSON.parse(readFileSync(0, 'utf8') || '{}');
  const command = input.tool_input?.command;
  if (input.agent_id || typeof command !== 'string' || !/\b(push|pr|pulls)\b/.test(command)) return 0;
  const cwd = input.cwd ?? process.cwd();
  const targets = targetsOf(command, JSON.stringify(input.tool_response ?? ''), cwd)
    .filter((target) => isOurs(target.dir));
  if (targets.length === 0) return 0;
  if (process.env.CLAUDE_CODE_REMOTE === 'true') {
    const said = noteForWaiter(targets, STATE_DIR);
    if (said) console.log(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PostToolUse', additionalContext: said } }));
    return 0;
  }
  const seen = await Promise.all(targets.slice(-3).map((target) => watch(target, input.transcript_path).catch(() => null)));
  const reports = seen.filter((report) => report !== null);
  if (reports.length === 0) return 0;
  process.stderr.write([...new Set(reports)].join('\n\n'));
  return 2;
}

// ---- cloud session ----

const notesIn = (stateDir) => path.join(stateDir, 'watch');

/** @param {{ kind: string, pr?: number, branch?: string }} target */
const noteFile = (stateDir, target) => path.join(notesIn(stateDir),
  `${target.kind === 'merge' || target.kind === 'develop' ? 'develop' : 'pr'}-${String(target.pr ?? target.branch ?? 'tip').replace(/[^\w.-]/g, '_')}.json`);

/** Whether a `--wait` of this machine runs. */
function waiterRuns(stateDir) {
  const { pid, at } = readJson(path.join(stateDir, 'waiter.json')) ?? {};
  // It writes at every round: a number that another process got since does not count.
  if (!Number.isInteger(pid) || pid === process.pid || !(Date.now() - at < 4 * POLL_MS)) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

/**
 * Notes what was sent to GitHub for `--wait`.
 * @param {ReturnType<typeof targetsOf>} targets @param {string} stateDir
 * @returns {string | null} What the session has to do, null when a waiter runs or there is nothing to watch.
 */
export function noteForWaiter(targets, stateDir) {
  let noted = false;
  for (const target of targets) {
    const branch = target.pr === undefined ? target.branch ?? branchOf(target.dir) : undefined;
    if (target.kind !== 'develop' && target.pr === undefined && (!branch || branch === 'develop' || branch === 'main')) continue;
    const item = target.kind === 'develop' ? target : { ...target, ...(branch ? { branch } : {}) };
    const file = noteFile(stateDir, item);
    writeJson(file, { ...item, green: readJson(file)?.green, added: Date.now() });
    noted = true;
  }
  if (!noted || waiterRuns(stateDir)) return null;
  return `CI of what was just sent is not watched yet. Start this once, as a background command with timeout 7200000: node "${fileURLToPath(import.meta.url)}" --wait\n` +
    'It ends when there is something to do. Until then do not poll, subscribe to the PR or report on its checks.';
}

/**
 * One look at everything noted.
 * @param {Api} api @param {string} stateDir
 * @returns {Promise<{ reports: string[], left: number }>} What the session has to act on and how much is still open.
 */
export async function lookAtNotes(api, stateDir, now = Date.now()) {
  const dir = notesIn(stateDir);
  const files = existsSync(dir) ? readdirSync(dir).filter((name) => name.endsWith('.json')).map((name) => path.join(dir, name)) : [];
  const reports = [];
  let left = 0;
  /** The notes about one thing: the PR and its merge come to be the same commit. @type {Map<string, { it: any, notes: { file: string, note: any }[] }>} */
  const open = new Map();
  // Pushed again meanwhile: that note is newer than what was found out here.
  const drop = ({ file, note }) => { if (readJson(file)?.added === note.added) rmSync(file, { force: true }); };
  await each(files, async (file) => {
    const note = readJson(file);
    if (note === null) return;
    try {
      const it = await resolveTarget(note, api);
      if (it === null) {
        // In a cloud session the PR is opened a moment after the push.
        if (now - note.added > SETTLE_MS) drop({ file, note });
        else left++;
        return;
      }
      const same = open.get(it.key) ?? { it, notes: [] };
      open.set(it.key, { it: same.it.pr === undefined ? it : same.it, notes: [...same.notes, { file, note }] });
    } catch {
      left++; // GitHub is unreachable now and then; the next round asks again.
    }
  });
  await each([...open.values()], async ({ it, notes }) => {
    const green = notes.some(({ note }) => note.green);
    const age = now - Math.max(...notes.map(({ note }) => note.added));
    try {
      const state = path.join(stateDir, `${it.key}.json`);
      const before = readJson(state);
      const { mine, reds, active, any, at } = await verdictOf(api, it);
      if (mine.length > 0) {
        if (before?.sha === at.sha && (before.told || before.feedback)) {
          left++; // said already; the next push changes the commit
        } else if (before?.told && !green) {
          // Fixed once and red again: for the feedback processing. A merge task (green) sees its PRs through.
          writeJson(state, { ...before, sha: at.sha, feedback: true });
          notes.forEach(drop);
        } else {
          writeJson(state, { sha: at.sha, told: now });
          reports.push(`${placeOf(at)} CI 红：\n${describe(mine)}`);
        }
      } else if (!active && (any ? age > 60_000 : age > SETTLE_MS)) {
        notes.forEach(drop);
        rmSync(state, { force: true });
        if (green) reports.push(!any ? `${placeOf(at)} 没有任何检查在跑。`
          : reds.length > 0 ? `${placeOf(at)} 没有新的红；红着的在 develop 上本来就红：\n${describe(reds)}` : `${placeOf(at)} CI 全绿。`);
      } else {
        left++;
      }
    } catch {
      left++;
    }
  });
  // Several that were superseded by the same commit say the same about it.
  return { reports: [...new Set(reports)], left };
}

/**
 * What `--wait` starts from: the PRs given by number, and develop when nothing was noted. Nothing noted does not mean
 * that nothing was sent: a session without the hook, or a merge by a subagent or a script, leaves no note.
 * @param {number[]} prs @param {string} stateDir
 */
export function noteToWait(prs, stateDir, now = Date.now()) {
  for (const pr of prs) {
    const note = { kind: 'pr', dir: '.', pr, green: true, added: now - 60_000 };
    writeJson(noteFile(stateDir, note), note);
  }
  const dir = notesIn(stateDir);
  if (existsSync(dir) && readdirSync(dir).some((name) => name.endsWith('.json'))) return;
  const note = { kind: 'develop', dir: '.', added: now };
  writeJson(noteFile(stateDir, note), note);
}

/** @param {number[]} prs PRs whose green counts, too. */
async function waitForChecks(prs) {
  noteToWait(prs, STATE_DIR);
  if (waiterRuns(STATE_DIR)) {
    console.log('已有一个在看，新加的由它一起看。');
    return;
  }
  const own = path.join(STATE_DIR, 'waiter.json');
  try {
    for (const start = Date.now(); ;) {
      writeJson(own, { pid: process.pid, at: Date.now() });
      const { reports, left } = await lookAtNotes(gh, STATE_DIR);
      if (reports.length > 0) {
        console.log(`【CI 有结果，自动转回】不是用户发的消息，不带任何新授权。\n${reports.join('\n')}\n` +
          '红的：先读失败日志定根因，修完推到同一个分支（已合进 develop 的另开 PR），不重跑碰运气、不放宽断言；与改动无关的说明依据并登记。' +
          (left > 0 ? `\n还有 ${left} 项没出结果：处理完再在后台起一次 --wait，不带 PR 号。` : ''));
        return;
      }
      if (left === 0) {
        console.log('要看的都有结论了，没有要处理的。不用向用户汇报这一条。');
        return;
      }
      if (Date.now() - start > WAIT_LIMIT_MS) {
        console.log(`还有 ${left} 项没出结果：在后台再起一次 --wait，不带 PR 号。不用向用户汇报这一条。`);
        return;
      }
      await sleep(POLL_MS);
    }
  } finally {
    if (readJson(own)?.pid === process.pid) rmSync(own, { force: true });
  }
}

// ---- sweep ----

/**
 * Everything red now, by the key its feedback item is filed under.
 * @param {Api} api
 * @returns {Promise<Map<string, { title: string, where: string, reds: Red[], file: string, sha: string }>>}
 */
export async function redNow(api) {
  const out = new Map();
  const newest = new Map();
  for (const run of (await api('actions/runs?branch=develop&event=push&per_page=100')).workflow_runs) {
    if (run.status !== 'completed' || !(run.conclusion === 'success' || BAD.has(run.conclusion))) continue;
    if (!newest.has(run.workflow_id) || newest.get(run.workflow_id).created_at < run.created_at) newest.set(run.workflow_id, run);
  }
  await each([...newest.values()].filter((run) => BAD.has(run.conclusion)), async (run) => {
    const { jobs } = await api(`actions/runs/${run.id}/jobs?per_page=100`);
    out.set(`develop:${run.workflow_id}`, {
      title: `[CI 红] develop：${run.name}`, where: `develop ${run.head_sha}`, file: `develop-${run.head_sha}`, sha: run.head_sha,
      reds: [{ name: run.name, url: run.html_url, jobs: jobs.filter((job) => BAD.has(job.conclusion)).map((job) => job.name), at: Date.parse(run.updated_at) }],
    });
  });
  // One query says which PRs have anything red at all; only those are looked at closely.
  const pulls = [];
  for (let after = 'null'; after !== '';) {
    const { data } = await api(`graphql:{ repository(owner: "hajisensai", name: "Fushi") { pullRequests(states: OPEN, baseRefName: "develop", first: 100, after: ${after}) {
      pageInfo { hasNextPage endCursor }
      nodes { number isDraft headRefName headRefOid author { login } commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
    } } }`);
    const page = data.repository.pullRequests;
    pulls.push(...page.nodes);
    after = page.pageInfo.hasNextPage ? JSON.stringify(page.pageInfo.endCursor) : '';
  }
  const suspects = pulls.filter((pull) => !pull.isDraft && OWNERS.includes(pull.author?.login.toLowerCase()) &&
    ['FAILURE', 'ERROR'].includes(pull.commits.nodes[0]?.commit.statusCheckRollup?.state));
  await each(suspects, async (pull) => {
    const reds = await newInPull(api, (await checksOf(api, pull.headRefOid)).reds, pull.headRefOid);
    if (reds.length === 0) return;
    out.set(`pr:${pull.number}`, {
      title: `[CI 红] PR #${pull.number}`, where: `PR #${pull.number}（作者 ${pull.author.login}，分支 ${pull.headRefName}）${pull.headRefOid}`,
      file: `pr-${pull.number}`, sha: pull.headRefOid, reds,
    });
  });
  return out;
}

/**
 * Which reds become feedback now and which items are over.
 * @param {Map<string, { reds: Red[] }>} red
 * @param {{ since: number, open: Record<string, { id: string }> }} state
 * @param {(entry: any) => 'feedback' | 'handled' | undefined} said What the hook on this machine left about it.
 */
export function sweepPlan(red, state, said, now) {
  const file = [...red].filter(([key, entry]) => {
    // A long-red check that turned up before the sweep existed has its history; only what is new gets filed.
    const reds = entry.reds.filter((it) => it.at >= state.since);
    if (key in state.open || reds.length === 0) return false;
    const word = said(entry);
    return word === 'feedback' || (word === undefined && now - Math.min(...reds.map((it) => it.at)) >= IDLE_LIMIT_MS);
  }).map(([key]) => key);
  return { file, close: Object.keys(state.open).filter((key) => !red.has(key)) };
}

async function sweep(checkout, dryRun) {
  const stateFile = path.join(STATE_DIR, 'sweep.json');
  const state = readJson(stateFile) ?? { since: Date.now(), open: {} };
  if (!dryRun) writeJson(stateFile, state);
  const service = path.join(checkout, 'services', 'leaderboard');
  const feedback = (...args) => execFileSync(process.execPath, ['scripts/feedback.mjs', ...args], { cwd: service, windowsHide: true, timeout: 180_000, encoding: 'utf8' });
  const log = (line) => appendFileSync(path.join(STATE_DIR, 'sweep.log'), `${new Date().toISOString()} ${line}\n`);
  const red = await redNow(gh);
  const said = (entry) => {
    const it = readJson(path.join(STATE_DIR, `${entry.file}.json`));
    if (it?.feedback && it.sha === entry.sha) return 'feedback';
    return it?.told && Date.now() - it.told < IDLE_LIMIT_MS && idleMs(it.transcript) < IDLE_LIMIT_MS ? 'handled' : undefined;
  };
  const plan = sweepPlan(red, state, said, Date.now());
  if (dryRun) {
    console.log(`现在红着 ${red.size} 处；会登记：${plan.file.join(' ') || '无'}；会结案：${plan.close.join(' ') || '无'}`);
    for (const [key, entry] of red) console.log(`\n${key}  ${entry.where}\n${describe(entry.reds)}`);
    return;
  }
  for (const key of plan.file) {
    const { title, where, reds } = red.get(key);
    const body = path.join(STATE_DIR, 'body.txt');
    writeFileSync(body, `CI 红了，超过 58 分钟没修好或修过一次又红，自动登记。\n\n位置：${where}\n\n${describe(reds)}\n\n` +
      '要做：读失败日志定根因再修（PR 的推回同一分支；develop 的另开 PR），不重跑碰运气、不放宽断言。' +
      '已被别的改动修好的，核对后结案。红消失后本条会自动结案。');
    const said = feedback('new', '--as', REPORTER, '--category', 'bug', '--title', title, '--file', body, '--force');
    const id = /建 1 条反馈：#([\w-]+)/.exec(said)?.[1];
    if (!id) throw new Error(`登记结果看不懂：${said.slice(-300)}`);
    state.open[key] = { id };
    writeJson(stateFile, state);
    log(`已登记 #${id} ${title}`);
  }
  for (const key of plan.close) {
    const { id } = state.open[key];
    // Someone may have settled it already; never reopen or overwrite that.
    if (new RegExp(`(?<![\\w-])${id}(?![\\w-])`).test(feedback('list', '--status', 'active'))) {
      feedback('status', id, 'closed', '--text', 'CI 已不再是红的（变绿、换了新提交、PR 已关闭，或剩下的红 develop 上本来就有），自动结案。', '--as', REPORTER);
    }
    delete state.open[key];
    writeJson(stateFile, state);
    log(`已结案 #${id} ${key}`);
  }
}

// ---- install ----

const claudeDirOf = (/** @type {string} */ home) => path.join(home, '.claude');
/** Written by --install: without the registration next to it, the user has switched the hook off. */
const installedOnce = (/** @type {string} */ home) => path.join(claudeDirOf(home), 'state', 'ci_red_watch', 'installed');

/** The registrations of this hook in [settings]. */
const registered = (/** @type {any} */ settings) =>
  allHooks(settings).filter((at) => at.event === 'PostToolUse' && runsOneOf(at.hook, [HOOK_FILE])).map((at) => at.hook);

/**
 * [settings] with the hook registered from [dir]; the same object when it already is.
 * @param {any} settings @param {string} dir
 */
export function withHook(settings, dir) {
  const command = hookCommand(dir, HOOK_FILE);
  const old = registered(settings);
  if (old.length > 0 && old.every((h) => h.command === command)) return settings;
  const next = structuredClone(settings);
  if (old.length > 0) {
    for (const h of registered(next)) h.command = command;
    return next;
  }
  next.hooks ??= {};
  (next.hooks.PostToolUse ??= []).push(
    { matcher: 'Bash|PowerShell', hooks: [{ type: 'command', command, asyncRewake: true, timeout: HOOK_TIMEOUT_S }] });
  return next;
}

/** @param {string} home */
function readSettings(home) {
  const file = path.join(claudeDirOf(home), 'settings.json');
  const old = existsSync(file) ? readFileSync(file, 'utf8') : null;
  return { file, old, settings: old === null ? {} : JSON.parse(old.replace(/^\uFEFF/, '')) };
}

/**
 * What the scheduler of this machine found wrong with itself, to the feedback (services/leaderboard/scripts/
 * sched_health.mjs). Here because this runs every ten minutes, whether or not the scheduler still does.
 * @param {string} checkout @param {boolean} dryRun
 */
export function schedHealth(checkout, dryRun, log = (line) => appendFileSync(path.join(STATE_DIR, 'sweep.log'), `${new Date().toISOString()} ${line}\n`)) {
  const script = path.join(checkout, 'services', 'leaderboard', 'scripts', 'sched_health.mjs');
  // A checkout from before there was one.
  if (!existsSync(script)) return;
  const said = execFileSync(process.execPath, [script, 'sweep', ...(dryRun ? ['--dry-run'] : [])],
    { windowsHide: true, timeout: 180_000, encoding: 'utf8' }).trim();
  if (dryRun) console.log(`\n调度体检：${said}`);
  else if (said !== '没有要写的') log(`调度体检：${said.replace(/\n/g, '；')}`);
}

/**
 * Cancels the Actions runs nobody waits for any more, with this machine's login: when GitHub's queue is long, the
 * hosted job that does it waits there too. It also notes how long the others wait, for [schedHealth] to report.
 */
export function actionsQueue(checkout, dryRun, log = (line) => appendFileSync(path.join(STATE_DIR, 'sweep.log'), `${new Date().toISOString()} ${line}\n`)) {
  const script = path.join(checkout, 'tool', 'ci_queue.mjs');
  // A checkout from before there was one.
  if (!existsSync(script)) return;
  const said = execFileSync(process.execPath, [script, 'sweep', ...(dryRun ? ['--dry-run'] : [])],
    { windowsHide: true, timeout: 600_000, encoding: 'utf8' }).trim();
  if (dryRun) console.log(`\nActions 队列：${said}`);
  else if (said) log(`Actions 队列：${said}`);
}

/**
 * Whether the setup of a checkout should install the hook here: a machine with Claude Code whose GitHub login may
 * push to the repository, that does not have it, or has it as a copy (as installed until 2027-01) or from a checkout
 * that is gone. Contributors, CI and cloud sessions are left alone.
 * @param {string} home @param {Api} api
 */
export async function wanted(home, api) {
  const claudeDir = claudeDirOf(home);
  if (process.env.CI || process.env.CLAUDE_CODE_REMOTE === 'true' || !existsSync(claudeDir)) return false;
  const own = registered(readSettings(home).settings);
  if (own.length === 0) {
    if (existsSync(installedOnce(home)) || oldCopy(claudeDir, HOOK_FILE) !== null) return false;
  } else if (own.every((h) => !runsCopy(claudeDir, h) && existsSync(hookScript(h.command) ?? ''))) return false;
  return (await api('')).permissions?.push === true;
}

/** @param {string} home @param {string} dir The tool/claude_hooks of the checkout that stays. */
export function install(home, dir) {
  if (!existsSync(path.join(dir, HOOK_FILE))) throw new Error(`no ${HOOK_FILE} in ${dir}: bring that checkout up to date first`);
  const { file, old, settings } = readSettings(home);
  const next = withHook(settings, dir);
  if (next !== settings) replaceSettings({ file, old, next }, `${file}.bak-ci-red-watch`);
  mkdirSync(path.dirname(installedOnce(home)), { recursive: true });
  writeFileSync(installedOnce(home), '');
  console.log(next === settings ? 'hook already registered' : `hook registered from ${dir} (backup: ${file}.bak-ci-red-watch)`);
}

if (process.argv[1]?.endsWith(HOOK_FILE)) {
  const args = process.argv.slice(2);
  const valueOf = (flag) => (args.includes(flag) ? args[args.indexOf(flag) + 1] : undefined);
  if (args.includes('--install')) {
    if (!args.includes('--if-maintainer') || await wanted(os.homedir(), gh).catch(() => false)) {
      // Setup runs in worktrees, which are deleted some day.
      const root = mainCheckout(path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..'));
      install(os.homedir(), path.join(root, 'tool', 'claude_hooks'));
    }
  } else if (args.includes('--wait')) {
    await waitForChecks(args.filter((arg) => /^#?\d+$/.test(arg)).map((arg) => Number(arg.replace('#', ''))));
  } else if (args.includes('--sweep')) {
    const checkout = valueOf('--checkout');
    if (!checkout) throw new Error('--sweep needs --checkout <dir>');
    const dryRun = args.includes('--dry-run');
    const failed = [];
    // Looks that have nothing to do with each other: one that fails must not cost the others.
    for (const [what, look] of [['', sweep], ['Actions 队列', actionsQueue], ['调度体检', schedHealth]]) {
      try {
        await look(checkout, dryRun);
      } catch (error) {
        mkdirSync(STATE_DIR, { recursive: true });
        appendFileSync(path.join(STATE_DIR, 'sweep.log'), `${new Date().toISOString()} ${what}失败：${error}\n`);
        failed.push(error);
      }
    }
    if (failed.length) throw failed[0];
  } else {
    // A hook that breaks must not disturb the conversation.
    process.exitCode = await hook().catch(() => 0);
  }
}
