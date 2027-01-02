import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { actionsQueue, checksOf, describe, failuresIn, IDLE_LIMIT_MS, install, isOurs, isTrusted, lookAtNotes, newInPull, newOnDevelop, noteForWaiter, noteToWait, onRed, OWNERS, redNow, resolveTarget, schedHealth, sweepPlan, targetsOf, turnEnded, wanted, withHook } from './ci_red_watch.mjs';

const CWD = path.resolve('/work');
const pull = 'https://github.com/hajisensai/Fushi/pull/42';

test('recognizes what a command sent to GitHub', () => {
  const one = (command, output = '') => targetsOf(command, output, CWD);
  assert.deepEqual(one('git push -u origin HEAD 2>&1'), [{ kind: 'push', dir: CWD, remote: 'origin' }]);
  assert.deepEqual(one('git push origin HEAD:refs/heads/fix/a'), [{ kind: 'push', dir: CWD, remote: 'origin', branch: 'fix/a' }]);
  assert.deepEqual(one('git -C sub -c a=b push origin fix/b 2>&1 | tail -3')[0].branch, 'fix/b');
  assert.equal(one('git -C "sub" push')[0].dir, path.join(CWD, 'sub'));
  assert.equal(one('cd sub && git push')[0].dir, path.join(CWD, 'sub'));
  assert.deepEqual(one('gh pr create --base develop --title x', `${pull}\n`), [{ kind: 'pr', dir: CWD, pr: 42 }]);
  assert.deepEqual(one('gh pr merge 42 --merge --admin'), [{ kind: 'merge', dir: CWD, pr: 42 }]);
  assert.deepEqual(one(`gh pr merge ${pull} --merge`), [{ kind: 'merge', dir: CWD, pr: 42 }]);
  assert.deepEqual(one('gh api -X PUT repos/hajisensai/Fushi/pulls/42/merge'), [{ kind: 'merge', dir: CWD, pr: 42 }]);
  for (const unnamed of ['gh api -X PUT "repos/hajisensai/Fushi/pulls/$N/merge"', 'gh pr merge "$N" --merge']) {
    assert.deepEqual(one(`for N in 1 2; do ${unnamed}; done`), [{ kind: 'develop', dir: CWD }], unnamed);
  }
  assert.deepEqual(one('if true; then git push origin x; fi'), [{ kind: 'push', dir: CWD, remote: 'origin', branch: 'x' }]);
  for (const other of [
    'git push --dry-run', 'git push origin --delete old', 'git log --grep push', 'echo "git push"', 'gh pr view 42',
    'git commit -m "gh pr merge 42"', "cat <<'E'\ngit push\nE",
  ]) assert.deepEqual(one(other), [], other);
});

const run = (id, conclusion, more = {}) => ({
  id, name: `w${id}`, workflow_id: id, event: 'push', status: conclusion ? 'completed' : 'in_progress', conclusion,
  created_at: '2026-12-30T01:00:00Z', updated_at: '2026-12-30T02:00:00Z', html_url: `u${id}`, head_sha: 'S', ...more,
});
const job = (name, conclusion) => ({ name, conclusion, completed_at: '2026-12-30T01:30:00Z' });

/** @param {Record<string, any>} routes the longest matching prefix answers */
const fake = (routes) => async (route) => {
  const key = Object.keys(routes).filter((it) => route.startsWith(it)).sort((a, b) => b.length - a.length)[0];
  assert.ok(key, route);
  return routes[key];
};

test('a commit is red from its first failed job on, and only its newest runs count', async () => {
  const api = fake({
    'actions/runs?head_sha=S': { workflow_runs: [
      run(1, 'failure'), run(1, 'success', { id: 11, created_at: '2026-12-30T01:10:00Z' }),
      run(2, 'cancelled'), run(3, null), run(4, null, { status: 'queued' }),
    ] },
    'actions/runs/3/jobs': { jobs: [job('unit 1', 'failure'), job('unit 2', null)] },
    'commits/S/status': { statuses: [
      { context: 'local-gate/tests', state: 'failure', description: '2 new red', updated_at: '2026-12-30T01:00:00Z' },
      { context: 'gate', state: 'failure', updated_at: '2026-12-30T01:00:00Z' },
    ] },
  });
  const { reds, active } = await checksOf(api, 'S');
  assert.deepEqual(reds.map((red) => [red.name, red.jobs]), [['w3', ['unit 1']], ['local-gate/tests', ['2 new red']]]);
  assert.equal(active, true);
});

test('desktop builds that did not start are a red of their commit, though its tests are green', async () => {
  for (const conclusion of ['failure', null]) {
    const api = fake({
      'actions/runs?head_sha=S': { workflow_runs: [run(1, conclusion, { name: 'release' }), run(2, 'skipped')] },
      'actions/runs/1/jobs': { jobs: [job('tests', 'success'), job('mark-publishable', 'failure')] },
      'commits/S/status': { statuses: [] },
    });
    assert.deepEqual((await checksOf(api, 'S')).reds.map((red) => red.jobs), [['mark-publishable']]);
  }
});

test('a merge is not blamed for what was red on develop before it', async () => {
  const api = fake({
    'actions/workflows/1/runs': { workflow_runs: [run(1, 'failure'), run(9, 'failure', { created_at: '2026-12-30T00:00:00Z' })] },
    'actions/runs/9/jobs': { jobs: [job('a', 'failure'), job('b', 'success')] },
  });
  const red = (jobs) => ({ name: 'w1', url: '', jobs, at: 0, workflow: 1, created: '2026-12-30T01:00:00Z' });
  assert.equal((await newOnDevelop(api, [red(['a'])])).length, 0);
  assert.equal((await newOnDevelop(api, [red(['a', 'b'])])).length, 1);
});

const STAMP = '2027-01-01T08:00:00.1234567Z ';
const logOf = (...lines) => lines.map((line) => `${STAMP}${line}`).join('\n');
/** What flutter_test_failures.dart prints. */
const flutterLog = (...tests) => logOf('Flutter test failures:', '- The Flutter test harness reported failures; see above', ...tests.flatMap(([suite, name]) => [`- ${name}`, `  suite: ${suite}`, '  error: x']));

test('a log names its failing tests alike on every runner and for every commit', () => {
  const here = failuresIn(flutterLog(['/home/runner/work/Fushi/Fushi/fushi/test/a_test.dart', 'keeps a (since 1a2b3c4d5e)']));
  assert.deepEqual([...here], ['test/a_test.dart: keeps a (since #)']);
  assert.deepEqual(failuresIn(flutterLog(['D:\\a\\Fushi\\Fushi\\fushi\\test\\a_test.dart', 'keeps a (since ffff0000)'])), here);
  assert.deepEqual(failuresIn(flutterLog(['test/a_test.dart', 'keeps a (since 9999999)'])), here);
  const group = '##[group]❌ /home/runner/work/Fushi/Fushi/fushi/test/b_test.dart: b holds (failed)';
  assert.deepEqual([...failuresIn(logOf(group, '##[error]11 tests passed, 1 failed.'))], ['test/b_test.dart: b holds']);
  assert.equal(failuresIn(logOf(group, '##[error]11 tests passed, 2 failed.')), null, 'one is not named');
  assert.deepEqual([...failuresIn(logOf('- 放行面只减不增（相对 0123abcd）', 'fushi_lints gate: 1 problem(s)'))], ['fushi_lints: - 放行面只减不增（相对 #）']);
  assert.equal(failuresIn(logOf('error: Undefined name', '##[error]Process completed with exit code 1.')), null);
});

test('a PR is called only for what it broke itself: failing tests that develop has too are not its own (BUG-7095)', async () => {
  const failed = (id, name, more = {}) => ({ ...job(name, 'failure'), id, steps: [{ conclusion: 'success' }, { conclusion: 'failure' }], ...more });
  const old = ['/home/runner/work/Fushi/Fushi/fushi/test/old_test.dart', 'was red'];
  const before = { created_at: '2026-12-30T00:10:00Z' };
  const look = async (jobs, logs, more = {}) => {
    const api = fake({
      'compare/develop...P': { merge_base_commit: { commit: { committer: { date: '2026-12-30T00:30:00Z' } } } },
      'actions/runs?branch=develop&event=push&status=failure': { workflow_runs: [run(9, 'failure', before)] },
      'actions/workflows/9/runs': { workflow_runs: [run(9, 'failure', before), run(9, 'cancelled', { id: 90, created_at: '2026-12-30T00:30:05Z' })] },
      'actions/runs/9/jobs': { jobs: [failed(nextJob + 900, 'tests (3)')] },
      [`actions/jobs/${nextJob + 900}/logs`]: flutterLog(old),
      ...Object.fromEntries(Object.entries(logs).map(([id, log]) => [`actions/jobs/${id}/logs`, log])),
      ...more,
    });
    const red = { name: 'main', url: 'u', jobs: jobs.map((it) => it.name), failed: jobs, at: 0 };
    return (await newInPull(api, [red], 'P')).map((it) => it.jobs);
  };
  let nextJob = 0;
  const ids = () => (nextJob += 10); // what a job's log said is kept by its number
  const here = flutterLog(['test/old_test.dart', 'was red']);

  let n = ids();
  assert.deepEqual(await look([failed(n, 'affected'), failed(n + 1, 'ci-failure')], { [n]: here }), []);
  n = ids();
  assert.deepEqual(await look([failed(n, 'affected'), failed(n + 1, 'package'), failed(n + 2, 'ci-failure')],
    { [n]: here, [n + 1]: flutterLog(old, ['test/new_test.dart', 'is red now']) }), [['package']]);
  n = ids();
  assert.deepEqual(await look([failed(n, 'analysis'), failed(n + 1, 'affected')], { [n]: logOf('error - undefined'), [n + 1]: here }), [['analysis']],
    'no tests named');
  n = ids();
  const two = failed(n, 'affected', { steps: [{ conclusion: 'failure' }, { conclusion: 'failure' }] });
  assert.deepEqual(await look([two], {}), [['affected']], 'a second step failed as well');
  n = ids();
  const since = { 'actions/workflows/9/runs': { workflow_runs: [run(9, 'failure', before), run(9, 'success', { id: 91, created_at: '2026-12-30T00:20:00Z' })] } };
  assert.deepEqual(await look([failed(n, 'affected')], { [n]: here }, since), [['affected']], 'green again when the PR started');
});

test('the sweep looks at develop and at the PRs of the two maintainers', async () => {
  const mine = (number, login, more = {}) => ({
    number, isDraft: false, author: { login }, headRefOid: `P${number}`, headRefName: 'r',
    commits: { nodes: [{ commit: { statusCheckRollup: { state: 'FAILURE' } } }] }, ...more,
  });
  const api = fake({
    'actions/runs?branch=develop': { workflow_runs: [
      run(1, 'failure'), run(2, 'failure'), run(2, 'success', { created_at: '2026-12-30T03:00:00Z' }),
      run(1, 'cancelled', { created_at: '2026-12-30T04:00:00Z' }),
    ] },
    'actions/runs/': { jobs: [job('a', 'failure')] },
    'graphql:': { data: { repository: { pullRequests: {
      pageInfo: { hasNextPage: false },
      nodes: [
        mine(5, 'W1ght'), mine(6, 'stranger'), mine(7, 'hajisensai', { isDraft: true }),
        mine(8, 'hajisensai', { commits: { nodes: [{ commit: { statusCheckRollup: { state: 'SUCCESS' } } }] } }),
      ],
    } } } },
    'actions/runs?head_sha=P5': { workflow_runs: [run(3, 'failure')] },
    'commits/P5/status': { statuses: [] },
  });
  assert.deepEqual([...(await redNow(api)).keys()], ['develop:1', 'pr:5']);
});

test('the sweep files a red once, after 58 minutes, unless its conversation is at it', () => {
  const now = 10 * IDLE_LIMIT_MS;
  const red = (at) => new Map([['pr:1', { reds: [{ name: '', url: '', jobs: [], at }] }]]);
  const plan = (entries, state = {}, said = undefined) => sweepPlan(entries, { since: 0, open: {}, ...state }, () => said, now);
  assert.deepEqual(plan(red(now - IDLE_LIMIT_MS)).file, ['pr:1']);
  assert.deepEqual(plan(red(now - IDLE_LIMIT_MS + 1)).file, []);
  assert.deepEqual(plan(red(0), {}, 'handled').file, []);
  assert.deepEqual(plan(red(now), {}, 'feedback').file, ['pr:1'], 'red again after a fix: at once');
  assert.deepEqual(plan(red(0), { since: 1 }).file, []);
  assert.deepEqual(plan(red(0), { open: { 'pr:1': { id: 'x' } } }), { file: [], close: [] });
  assert.deepEqual(plan(new Map(), { open: { 'pr:1': { id: 'x' } } }).close, ['pr:1']);
});

test('a red wakes a conversation only between turns, once, and while it is fresh', () => {
  const at = (more) => onRed({ redAt: 1000, now: 2000, turnEnded: true, ...more });
  assert.equal(at({}), 'wake');
  assert.equal(at({ turnEnded: false }), 'wait');
  assert.equal(at({ told: 1500 }), 'feedback');
  assert.equal(at({ now: 1000 + IDLE_LIMIT_MS, turnEnded: false }), 'feedback');
});

test('a turn has ended when the last word is a finished answer', (t) => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'ci-red-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = path.join(dir, 't.jsonl');
  const ended = (...entries) => {
    writeFileSync(file, `${entries.map((it) => JSON.stringify(it)).join('\n')}\n`);
    return turnEnded(file);
  };
  const said = (stop_reason, more = {}) => ({ type: 'assistant', message: { stop_reason }, ...more });
  assert.equal(ended(said('end_turn'), { type: 'system' }), true);
  assert.equal(ended(said('end_turn'), { type: 'user' }), false);
  assert.equal(ended(said('tool_use')), false);
  assert.equal(ended(said('tool_use'), said('end_turn', { isSidechain: true })), false);
  assert.equal(turnEnded(path.join(dir, 'none')), false);
});

test('setup installs it for who may push, from the checkout that stays, and respects switching it off', async (t) => {
  const home = mkdtempSync(path.join(os.tmpdir(), 'ci-red-'));
  // Where this test runs is neither CI nor a cloud session to it, whichever it is.
  const was = ['CI', 'CLAUDE_CODE_REMOTE'].map((name) => [name, process.env[name]]);
  for (const [name] of was) delete process.env[name];
  t.after(() => {
    rmSync(home, { recursive: true, force: true });
    for (const [name, value] of was) {
      if (value === undefined) delete process.env[name];
      else process.env[name] = value;
    }
  });
  const may = (push) => async () => ({ permissions: { push } });
  assert.equal(await wanted(home, may(true)), false, 'no Claude Code');
  mkdirSync(path.join(home, '.claude/hooks'), { recursive: true });
  assert.equal(await wanted(home, may(true)), true);
  assert.equal(await wanted(home, may(false)), false, 'a contributor');
  const copy = path.join(home, '.claude/hooks/ci_red_watch.mjs');
  const settings = path.join(home, '.claude/settings.json');
  const runs = (script) => writeFileSync(settings, `\uFEFF${JSON.stringify({ a: '中', hooks: { PostToolUse: [
    { matcher: 'Bash', hooks: [{ type: 'command', command: `node "${script.replaceAll('\\', '/')}"`, timeout: 9 }] }] } })}`);
  writeFileSync(copy, '');
  assert.equal(await wanted(home, may(true)), false, 'switched off');
  runs(copy);
  assert.equal(await wanted(home, may(true)), true, 'a copy, which falls behind');
  const dir = path.join(home, 'checkout/tool/claude_hooks');
  assert.throws(() => install(home, dir), /up to date/, 'nothing to point to');
  mkdirSync(dir, { recursive: true });
  writeFileSync(path.join(dir, 'ci_red_watch.mjs'), '');
  t.mock.method(console, 'log', () => {});
  install(home, dir);
  const now = JSON.parse(readFileSync(settings, 'utf8'));
  assert.equal(now.a, '中');
  assert.deepEqual(now.hooks.PostToolUse, [{ matcher: 'Bash', hooks: [
    { type: 'command', command: `node "${dir.replaceAll('\\', '/')}/ci_red_watch.mjs"`, timeout: 9 }] }], 'led to the checkout in place');
  assert.equal(await wanted(home, may(true)), false, 'installed');
  rmSync(dir, { recursive: true });
  assert.equal(await wanted(home, may(true)), true, 'its checkout is gone');
  rmSync(copy);
  writeFileSync(settings, '{}');
  assert.equal(await wanted(home, may(true)), false, 'switched off again: the mark of the installation stays');
  process.env.CI = '1';
  runs(copy);
  assert.equal(await wanted(home, may(true)), false, 'CI');
  delete process.env.CI;
  process.env.CLAUDE_CODE_REMOTE = 'true';
  assert.equal(await wanted(home, may(true)), false, 'a cloud session');
});

test('only names from our own branches reach a conversation, as one plain line', () => {
  const pull = (login, full_name) => ({ user: { login }, head: { repo: full_name && { full_name } } });
  assert.equal(isTrusted(pull('W1ght', 'hajisensai/fushi')), true);
  assert.equal(isTrusted(pull('W1ght', 'W1ght/hibiki')), true, 'their own fork');
  assert.equal(isTrusted(pull('W1ght', 'stranger/fushi')), false);
  assert.equal(isTrusted(pull('stranger', 'stranger/fushi')), false);
  assert.equal(isTrusted(pull('stranger', 'hajisensai/fushi')), false);
  assert.equal(isTrusted(pull('W1ght', null)), false);
  const text = describe([{ name: 'a\n\nb\u001b', url: 'u', jobs: ['x\r\ny'.padEnd(500, 'z')], at: 0 }]);
  assert.equal(text.split('\n').length, 2);
  assert.ok(text.startsWith('- a b：x y') && text.length < 200);
});

test('a PR from a maintainer\'s fork is found by where the branch was pushed', async (t) => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'ci-red-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  execFileSync('git', ['init', '-q', '-b', 'fix/a', dir]);
  assert.equal(isOurs(dir), false);
  execFileSync('git', ['-C', dir, 'remote', 'add', 'origin', 'https://github.com/hajisensai/hibiki.git']);
  assert.equal(isOurs(dir), true, 'the old name of the repository');
  execFileSync('git', ['-C', dir, 'remote', 'add', 'fork', 'git@github.com:W1ght/hibiki.git']);
  const pull = { number: 7, state: 'open', user: { login: 'W1ght' }, head: { sha: 'F', repo: { full_name: 'W1ght/hibiki' } } };
  const api = async (route) => {
    if (route === 'pulls/7') return pull;
    return route.includes('head=W1ght:fix%2Fa&') ? [pull] : [];
  };
  const found = { key: 'pr-7', pr: 7, sha: 'F', develop: false };
  const pushed = (command) => resolveTarget(targetsOf(command, '', dir)[0], api);
  assert.deepEqual(await pushed('git push -u fork HEAD'), found);
  assert.deepEqual(await pushed('git push https://github.com/W1ght/hibiki.git HEAD:fix/a'), found);
  assert.equal(await pushed('git push origin HEAD'), null, 'the main repository has no such PR');
  execFileSync('git', ['-C', dir, 'remote', 'set-url', '--push', 'origin', 'https://github.com/W1ght/hibiki']);
  assert.deepEqual(await pushed('git push'), found, 'fetches from the main repository, pushes to the fork');
});

test('cloud: what is sent is noted, the session is asked for one waiter, and that says only what needs doing', async (t) => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'ci-red-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const notes = () => readdirSync(path.join(dir, 'watch')).sort();
  const say = (target) => noteForWaiter([{ dir, ...target }], dir);
  assert.equal(say({ kind: 'push', branch: 'develop' }), null, 'nothing of it is a PR');
  assert.match(say({ kind: 'pr', pr: 7 }), /background command.*ci_red_watch\.mjs" --wait/s);
  writeFileSync(path.join(dir, 'waiter.json'), JSON.stringify({ pid: process.ppid, at: Date.now() }));
  assert.equal(say({ kind: 'push', branch: 'claude/x' }), null, 'one runs');
  writeFileSync(path.join(dir, 'waiter.json'), JSON.stringify({ pid: process.ppid, at: Date.now() - 3600_000 }));
  assert.notEqual(say({ kind: 'push', branch: 'claude/x' }), null, 'its number belongs to another process now');
  assert.deepEqual(notes(), ['pr-7.json', 'pr-claude_x.json']);

  let head = 'A';
  const runs = { A: [run(1, null)], B: [run(1, 'success')], C: [run(1, 'failure')] };
  const api = async (route) => {
    if (route === 'pulls/7') return { number: 7, state: 'open', user: { login: 'hajisensai' }, head: { sha: head, repo: { full_name: 'hajisensai/fushi' } } };
    if (route.startsWith('pulls?')) return [];
    if (route.endsWith('/jobs?per_page=100')) return { jobs: head === 'A' ? [] : [job('unit', 'failure')] };
    if (route.startsWith('commits/')) return { statuses: [] };
    return { workflow_runs: runs[/head_sha=(\w+)/.exec(route)[1]] };
  };
  const later = Date.now() + 120_000;
  assert.deepEqual(await lookAtNotes(api, dir, later), { reports: [], left: 2 }, 'running; the other PR may still be opened');
  assert.deepEqual(await lookAtNotes(api, dir, later + 3600_000), { reports: [], left: 1 }, 'a branch without a PR is let go');
  head = 'C';
  const red = await lookAtNotes(api, dir, later);
  assert.match(red.reports.join(), /PR #7（C） CI 红：\n- w1：unit/);
  assert.deepEqual(await lookAtNotes(api, dir, later), { reports: [], left: 1 }, 'one commit is said once');
  head = 'D';
  runs.D = runs.C;
  assert.deepEqual(await lookAtNotes(api, dir, later), { reports: [], left: 0 }, 'red again after a fix: for the sweep');
  assert.equal(JSON.parse(readFileSync(path.join(dir, 'pr-7.json'), 'utf8')).feedback, true);

  // Green is news only to who waits for it by number, and that one sees a PR through every red.
  head = 'B';
  say({ kind: 'pr', pr: 7 });
  assert.deepEqual(await lookAtNotes(api, dir, later), { reports: [], left: 0 });
  assert.ok(!existsSync(path.join(dir, 'pr-7.json')), 'green: counted anew');
  for (const [sha, said] of [['C', /红/], ['D', /红/], ['B', /全绿/]]) {
    head = sha;
    writeFileSync(path.join(dir, 'watch', 'pr-7.json'), JSON.stringify({ kind: 'pr', dir, pr: 7, green: true, added: Date.now() }));
    assert.match((await lookAtNotes(api, dir, later)).reports.join(), said, sha);
  }
  assert.deepEqual(notes(), []);
});

test('cloud: a merge is followed in develop until something has judged it', async (t) => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'ci-red-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const notes = () => readdirSync(path.join(dir, 'watch')).sort();
  const merged = { number: 7, state: 'closed', merged: true, merge_commit_sha: 'M', base: { ref: 'develop' } };
  const runs = { M: [run(1, null, { status: 'queued' })], T: [run(1, null)] };
  const api = async (route) => {
    if (route === 'pulls/7') return merged;
    if (route === 'branches/develop') return { commit: { sha: 'T' } };
    if (route.startsWith('commits/')) return { statuses: [] };
    if (route.startsWith('actions/workflows/')) return { workflow_runs: [] };
    if (route.endsWith('jobs?per_page=100')) return { jobs: runs.T[0].conclusion ? [job('unit', 'failure')] : [] };
    return { workflow_runs: runs[/head_sha=(\w+)/.exec(route)[1]] };
  };
  const later = Date.now() + 3600_000;
  const look = () => lookAtNotes(api, dir, later);

  // Nothing was noted (no hook, merged by a script): develop itself, not "all done".
  noteToWait([], dir);
  assert.deepEqual(notes(), ['develop-tip.json']);
  assert.deepEqual(await look(), { reports: [], left: 1 });
  rmSync(path.join(dir, 'watch', 'develop-tip.json'));

  // The note of the push outlives the merge; with the merge's own it is one thing.
  noteForWaiter([{ kind: 'pr', dir, pr: 7 }], dir);
  noteToWait([], dir);
  assert.deepEqual(notes(), ['pr-7.json'], 'something is noted');
  assert.deepEqual(await look(), { reports: [], left: 1 });
  noteForWaiter([{ kind: 'merge', dir, pr: 7 }], dir);
  assert.deepEqual(await look(), { reports: [], left: 1 });

  // The next push to develop cancelled its runs: that one's say how it went.
  runs.M = [run(1, 'cancelled')];
  assert.deepEqual(await look(), { reports: [], left: 1 });
  runs.T = [run(1, 'failure', { head_sha: 'T' })];
  const red = await look();
  assert.equal(red.reports.length, 1);
  assert.match(red.reports[0], /^develop（T） CI 红：\n- w1：unit/);
  assert.deepEqual(await look(), { reports: [], left: 1 }, 'said once');
  runs.T = [run(1, 'success')];
  assert.deepEqual(await look(), { reports: [], left: 0 });
  assert.deepEqual(notes(), []);
});

test('cloud: the hook answers at once and leaves the polling to the session', (t) => {
  const home = mkdtempSync(path.join(os.tmpdir(), 'ci-red-'));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  execFileSync('git', ['init', '-q', '-b', 'claude/x', home]);
  execFileSync('git', ['-C', home, 'remote', 'add', 'origin', 'https://github.com/hajisensai/Fushi']);
  const hook = (more = {}) => spawnSync(process.execPath, [fileURLToPath(new URL('./ci_red_watch.mjs', import.meta.url))], {
    input: JSON.stringify({ tool_input: { command: 'git push -u origin HEAD' }, cwd: home, ...more }), encoding: 'utf8', timeout: 20_000,
    env: { ...process.env, HOME: home, USERPROFILE: home, CLAUDE_CODE_REMOTE: 'true' },
  });
  assert.equal(hook({ agent_id: 'a' }).stdout, '', 'a subagent');
  const said = hook();
  assert.equal(said.status, 0, said.stderr);
  assert.match(JSON.parse(said.stdout).hookSpecificOutput.additionalContext, /--wait/);
  assert.equal(hook({ tool_input: { command: 'git status # push' } }).stdout, '');
});

test('installing keeps other hooks and is idempotent', () => {
  const before = { a: 1, hooks: { PostToolUse: [{ matcher: 'X', hooks: [] }], Stop: [] } };
  const after = withHook(before, 'C:\\h\\tool\\claude_hooks');
  assert.equal(after.hooks.PostToolUse.length, 2);
  assert.deepEqual(after.hooks.Stop, []);
  assert.equal(after.hooks.PostToolUse[1].hooks[0].asyncRewake, true);
  assert.equal(after.hooks.PostToolUse[1].hooks[0].command.replaceAll('\\', '/'), 'node "C:/h/tool/claude_hooks/ci_red_watch.mjs"');
  assert.equal(withHook(after, 'C:\\h\\tool\\claude_hooks'), after);
  assert.equal(withHook(after, '/elsewhere/tool/claude_hooks').hooks.PostToolUse.length, 2, 'moved, not added');
});

test('OWNERS is the merge allowlist', () => {
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
  const workflow = readFileSync(path.join(root, '.github/workflows/pr-merge-gate.yml'), 'utf8');
  assert.deepEqual(/ALLOWED_AUTHORS: '([^']+)'/.exec(workflow)[1].toLowerCase().split(' '), OWNERS);
});

test('the sweep looks after the Actions queue, from a checkout that knows how', () => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'ci-queue-'));
  try {
    const lines = [];
    const look = () => actionsQueue(root, false, (line) => lines.push(line));
    look();
    mkdirSync(path.join(root, 'tool'));
    const script = path.join(root, 'tool', 'ci_queue.mjs');
    writeFileSync(script, '');
    look();
    assert.deepEqual(lines, [], 'nothing done, nothing logged');
    writeFileSync(script, 'console.log(process.argv.slice(2).join())');
    look();
    assert.deepEqual(lines, ['Actions 队列：sweep']);
    writeFileSync(script, 'process.exit(1)');
    assert.throws(look);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('the sweep takes the health of the scheduler along, from a checkout that knows how', () => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'sched-health-'));
  try {
    const lines = [];
    const look = () => schedHealth(root, false, (line) => lines.push(line));
    look();
    assert.deepEqual(lines, [], 'a checkout from before there was a script');
    const dir = path.join(root, 'services', 'leaderboard', 'scripts');
    mkdirSync(dir, { recursive: true });
    const script = path.join(dir, 'sched_health.mjs');
    writeFileSync(script, "console.log('没有要写的')");
    look();
    assert.deepEqual(lines, [], 'nothing to say every ten minutes');
    writeFileSync(script, 'console.log(process.argv.slice(2).join())');
    look();
    assert.deepEqual(lines, ['调度体检：sweep']);
    writeFileSync(script, 'process.exit(1)');
    assert.throws(look);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
