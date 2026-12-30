import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { checksOf, IDLE_LIMIT_MS, newOnDevelop, OWNERS, redNow, sweepPlan, targetsOf, withHook } from './ci_red_watch.mjs';

const CWD = path.resolve('/work');
const pull = 'https://github.com/hajisensai/Fushi/pull/42';

test('recognizes what a command sent to GitHub', () => {
  const one = (command, output = '') => targetsOf(command, output, CWD);
  assert.deepEqual(one('git push -u origin HEAD'), [{ kind: 'push', dir: CWD }]);
  assert.deepEqual(one('git push origin HEAD:refs/heads/fix/a'), [{ kind: 'push', dir: CWD, branch: 'fix/a' }]);
  assert.deepEqual(one('git -C sub -c a=b push origin fix/b 2>&1 | tail -3')[0].branch, 'fix/b');
  assert.equal(one('git -C "sub" push')[0].dir, path.join(CWD, 'sub'));
  assert.equal(one('cd sub && git push')[0].dir, path.join(CWD, 'sub'));
  assert.deepEqual(one('gh pr create --base develop --title x', `${pull}\n`), [{ kind: 'pr', dir: CWD, pr: 42 }]);
  assert.deepEqual(one('gh pr merge 42 --merge --admin'), [{ kind: 'merge', dir: CWD, pr: 42 }]);
  assert.deepEqual(one(`gh pr merge ${pull} --merge`), [{ kind: 'merge', dir: CWD, pr: 42 }]);
  assert.deepEqual(one('gh api -X PUT repos/hajisensai/Fushi/pulls/42/merge'), [{ kind: 'merge', dir: CWD, pr: 42 }]);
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

test('a merge is not blamed for what was red on develop before it', async () => {
  const api = fake({
    'actions/workflows/1/runs': { workflow_runs: [run(1, 'failure'), run(9, 'failure', { created_at: '2026-12-30T00:00:00Z' })] },
    'actions/runs/9/jobs': { jobs: [job('a', 'failure'), job('b', 'success')] },
  });
  const red = (jobs) => ({ name: 'w1', url: '', jobs, at: 0, workflow: 1, created: '2026-12-30T01:00:00Z' });
  assert.equal((await newOnDevelop(api, [red(['a'])])).length, 0);
  assert.equal((await newOnDevelop(api, [red(['a', 'b'])])).length, 1);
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
  const plan = (entries, state = {}, handled = false) => sweepPlan(entries, { since: 0, open: {}, ...state }, () => handled, now);
  assert.deepEqual(plan(red(now - IDLE_LIMIT_MS)).file, ['pr:1']);
  assert.deepEqual(plan(red(now - IDLE_LIMIT_MS + 1)).file, []);
  assert.deepEqual(plan(red(0), {}, true).file, []);
  assert.deepEqual(plan(red(0), { since: 1 }).file, []);
  assert.deepEqual(plan(red(0), { open: { 'pr:1': { id: 'x' } } }), { file: [], close: [] });
  assert.deepEqual(plan(new Map(), { open: { 'pr:1': { id: 'x' } } }).close, ['pr:1']);
});

test('installing keeps other hooks and is idempotent', () => {
  const before = { a: 1, hooks: { PostToolUse: [{ matcher: 'X', hooks: [] }], Stop: [] } };
  const after = withHook(before, 'C:\\h\\ci_red_watch.mjs');
  assert.equal(after.hooks.PostToolUse.length, 2);
  assert.deepEqual(after.hooks.Stop, []);
  assert.equal(after.hooks.PostToolUse[1].hooks[0].asyncRewake, true);
  assert.equal(withHook(after, 'elsewhere/ci_red_watch.mjs'), after);
});

test('OWNERS is the merge allowlist', () => {
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
  const workflow = readFileSync(path.join(root, '.github/workflows/pr-merge-gate.yml'), 'utf8');
  assert.deepEqual(/ALLOWED_AUTHORS: '([^']+)'/.exec(workflow)[1].toLowerCase().split(' '), OWNERS);
});
