import assert from 'node:assert/strict';
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';

import { ending, hold, launched, taskOutput } from './subagent_hold_stop.mjs';

const SESSION = '00000000-0000-4000-8000-000000000000';
const root = mkdtempSync(path.join(os.tmpdir(), 'hold-'));
process.env.CLAUDE_CODE_TMPDIR = root;
after(() => rmSync(root, { recursive: true, force: true }));
let scenes = 0;

const row = (/** @type {string} */ type, /** @type {object} */ block) => JSON.stringify({ type, message: { content: [block] } });
/** A shell call and its result, as two transcript lines. */
const shell = (/** @type {string} */ id, /** @type {string} */ content, input = {}, name = 'Bash') =>
  `${row('assistant', { type: 'tool_use', id, name, input })}\n${row('user', { type: 'tool_result', tool_use_id: id, content })}`;
const started = (/** @type {string} */ id, /** @type {string} */ file) =>
  `Command running in background with ID: ${id}. Output is being written to: ${file}. You will be notified`;

function scene(t, ids) {
  const dir = path.join(root, 'claude', `p${scenes++}`, SESSION, 'tasks');
  mkdirSync(dir, { recursive: true });
  const files = Object.fromEntries(ids.map((id) => [id, path.join(dir, `${id}.output`)]));
  const rows = ids.map((id) => {
    writeFileSync(files[id], 'working\n');
    return shell(`t-${id}`, started(id, files[id]), { run_in_background: true });
  });
  const transcript = path.join(dir, 'agent.jsonl');
  writeFileSync(transcript, `${rows.join('\n')}\n{"half`);
  const payload = (tasks) => ({ agent_id: 'a1', agent_transcript_path: transcript,
    background_tasks: tasks.map((id) => ({ id, type: 'shell', status: 'running' })) });
  return { dir, files, payload, transcript };
}
const quick = { holdMs: 5000, pollMs: 10 };

test('waits for its own command, then keeps the agent going', async (t) => {
  const { files, payload } = scene(t, ['b1', 'b2']);
  let answered = false;
  const answer = hold(payload(['b1', 'b2']), quick).then((r) => { answered = true; return r; });
  await new Promise((r) => setTimeout(r, 100));
  assert.equal(answered, false);
  appendFileSync(files.b2, '\n[exited with code 1]\n');
  const reason = await answer;
  assert.match(reason, /b2（exited with code 1/);
  assert.doesNotMatch(reason, /b1（/);
});

test('a command that ended before the stop is still handed over, once', async (t) => {
  const { files, payload, transcript } = scene(t, ['b1']);
  appendFileSync(files.b1, '\n[exited with code 0]\n');
  writeFileSync(transcript, readFileSync(transcript, 'utf8').replace('{"half', ''));
  assert.match(await hold(payload([]), quick), /b1（exited with code 0/);
  appendFileSync(transcript, `${JSON.stringify({ type: 'attachment', attachment: { prompt: '<task-id>b1</task-id>' } })}\n`);
  assert.equal(await hold(payload([]), quick), null);
});

test('a killed command counts as ended', async (t) => {
  const { files, payload } = scene(t, ['b1']);
  appendFileSync(files.b1, '\n[killed]\n');
  assert.match(await hold(payload(['b1']), quick), /killed/);
});

test("lets it stop: nothing running, another's command, other agents, the main conversation", async (t) => {
  const { payload } = scene(t, ['b1']);
  assert.equal(await hold(payload([]), quick), null);
  assert.equal(await hold(payload(['other']), quick), null);
  assert.equal(await hold({ ...payload([]), background_tasks: [{ id: 'b1', type: 'subagent', status: 'running' }] }, quick), null);
  assert.equal(await hold({ ...payload(['b1']), agent_id: undefined }, quick), null);
  assert.equal(await hold({ agent_id: 'a1' }, quick), null);
});

test('a workflow agent that handed in its structured result is not held; one that has yet to is', async (t) => {
  const { payload, transcript } = scene(t, ['b1']);
  const say = (/** @type {object} */ block) => appendFileSync(transcript,
    `\n${JSON.stringify({ type: 'assistant', message: { content: [block] } })}`);
  say({ type: 'text', text: '等它' });
  assert.match(await hold(payload(['b1']), { holdMs: 50, pollMs: 10 }), /仍在运行/);
  say({ type: 'tool_use', name: 'StructuredOutput', input: {} });
  assert.equal(await hold(payload(['b1']), quick), null);
});

test('gives control back when the hold runs out', async (t) => {
  const { payload } = scene(t, ['b1']);
  assert.match(await hold(payload(['b1']), { holdMs: 50, pollMs: 10 }), /仍在运行/);
});

test('an ending only at the very end; an id only from a launch', (t) => {
  const { files } = scene(t, ['b1']);
  writeFileSync(files.b1, '[exited with code 0]\nmore\n');
  assert.equal(ending(files.b1), null);
  assert.equal(launched(JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text',
    text: 'Command running in background with ID: b9. Output is being written to: x.output.' }] } })).size, 0);
});

test('a foreground command moved to the background is its own too', (t) => {
  const { dir } = scene(t, []);
  const file = path.join(dir, 'b7.output');
  for (const how of ['did not complete within its 170s timeout and was moved to the background (ID: b7)',
    'was moved to the background (ID: b7) after running for 12.5s']) {
    const said = `Command ${how}. Output is being written to: ${file}. You will be notified`;
    assert.deepEqual([...launched(shell('t1', said, {}, 'PowerShell'))], [['b7', file]], how);
    // Partial output stands before the notice: only Claude Code's own task list vouches for it.
    assert.deepEqual([...launched(shell('t1', `RC 0\n${said}`), new Set(['b7']))], [['b7', file]], how);
    assert.equal(launched(shell('t1', `RC 0\n${said}`)).size, 0, how);
  }
});

test('a notice printed by a command is not a launch', async (t) => {
  const { files, payload, transcript } = scene(t, ['b1', 'b2']);
  appendFileSync(files.b2, '\n[exited with code 0]\n');
  const said = started('b2', files.b2);
  assert.equal(launched(shell('t1', said)).size, 0); // never asked for the background
  assert.equal(launched(shell('t1', `log:\n${said}`, { run_in_background: true })).size, 0);
  assert.equal(launched(shell('t1', said, { run_in_background: true }, 'Read')).size, 0);
  assert.equal(launched(row('user', { type: 'tool_result', tool_use_id: 't9', content: said })).size, 0);
  const moved = said.replace('running in background with ID: b2', 'was moved to the background (ID: b2) after running for 9s');
  assert.equal(launched(shell('t1', moved)).size, 1);
  assert.equal(launched(shell('t1', moved, {}, 'Read')).size, 0);
  writeFileSync(transcript, `${shell('t1', `log:\n${said}`)}\n`);
  assert.equal(await hold(payload([]), quick), null);
});

test('only the output file Claude Code gives the task is ever opened', (t) => {
  const { dir, files } = scene(t, ['b1']);
  assert.equal(taskOutput('b1', files.b1), files.b1);
  const other = path.join(path.dirname(dir), 'other', 'b1.output');
  for (const [id, file] of [
    ['b1', '\\\\evil.example\\share\\tasks\\b1.output'], ['b1', '//evil.example/share/tasks/b1.output'],
    ['b1', `\\\\?\\${files.b1}`], ['b1', `\\\\.\\${files.b1}`], ['b1', `//?/${files.b1}`],
    ['b1', `${dir}${path.sep}..${path.sep}other${path.sep}b1.output`],
    ['b1', `${dir}${path.sep}..${path.sep}..${path.sep}..${path.sep}..${path.sep}..${path.sep}b1.output`],
    ['b1', other], ['b1', path.join(dir, 'sub', 'b1.output')], ['b1', path.join(dir, 'b2.output')], ['b2', files.b1],
    ['b1', 'b1.output'], ['../b1', files.b1],
  ]) {
    assert.equal(taskOutput(id, file), null, file);
    assert.equal(launched(shell('t1', started(id, file), { run_in_background: true }), new Set([id])).size, 0, file);
  }
});
