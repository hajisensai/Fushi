import assert from 'node:assert/strict';
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';

import { ending, FULL_HOLD_FLAG, hold, HOLD_MS, holdLimit, launched, messageWatch, STALL_ENV, taskOutput } from './subagent_hold_stop.mjs';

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

test('waits the full hour only where the session allows it', async (t) => {
  const env = { [STALL_ENV]: String(HOLD_MS + 1) };
  const args = ['node', FULL_HOLD_FLAG];
  const backup = path.join(root, 'settings.bak');
  const began = (/** @type {number} */ offset) => JSON.stringify({ type: 'user', timestamp: new Date(Date.now() + offset).toISOString() });
  assert.equal(holdLimit(args, env, began(0), backup), HOLD_MS); // never changed by an install
  writeFileSync(backup, '{}');
  assert.equal(holdLimit(args, env, began(60000), backup), HOLD_MS);
  assert.equal(holdLimit(args, env, began(-60000), backup), 270000); // was running when the limits were raised
  assert.equal(holdLimit(['node'], env, began(60000), backup), 270000); // hook timeout still 330 s
  assert.equal(holdLimit(args, {}, began(60000), backup), 270000); // killed as stalled at 600 s
  const { payload } = scene(t, ['b1']);
  t.mock.timers.enable({ apis: ['Date'] });
  const answer = hold(payload(['b1']), { holdMs: HOLD_MS, pollMs: 10 });
  let reason = null;
  answer.then((r) => { reason = r; });
  t.mock.timers.tick(HOLD_MS - 1000);
  await new Promise((r) => setTimeout(r, 100));
  assert.equal(reason, null);
  t.mock.timers.tick(1000);
  assert.match(await answer, /判断是否卡死/);
});

test('a message from the main conversation ends the wait, once', async (t) => {
  const { dir, payload, transcript } = scene(t, ['b1']);
  const main = path.join(dir, 'main.jsonl');
  const at = (/** @type {number} */ s) => new Date(Date.UTC(2026, 0, 1, 0, 0, s)).toISOString();
  const send = (/** @type {string} */ to, /** @type {number} */ s) => JSON.stringify({ type: 'assistant', timestamp: at(s),
    message: { content: [{ type: 'tool_use', name: 'SendMessage', input: { to, message: 'x' } }] } });
  const told = (/** @type {number} */ s) => appendFileSync(transcript,
    `\n${JSON.stringify({ type: 'user', timestamp: at(s), message: { content: 'x' } })}\n`);
  told(10);
  writeFileSync(main, `${send('a1', 5)}\n${send('a2', 20)}\n`); // heard already; for another agent
  const ask = () => hold({ ...payload(['b1']), transcript_path: main }, { holdMs: 300, pollMs: 10 });
  assert.match(await ask(), /仍在运行，会继续/);
  const waiting = ask();
  const line = send('a1', 30);
  appendFileSync(main, line.slice(0, 40)); // written in two parts
  await new Promise((r) => setTimeout(r, 50));
  appendFileSync(main, `${line.slice(40)}\n`);
  assert.match(await waiting, /新消息/);
  assert.match(await ask(), /新消息/); // sent before this wait began, still unheard
  told(40);
  assert.match(await ask(), /仍在运行，会继续/);
});

test('a message sent to the name of the agent ends the wait at once', async (t) => {
  const { dir, payload, transcript } = scene(t, ['b1']);
  const main = path.join(dir, 'main.jsonl');
  const at = (/** @type {number} */ s) => new Date(Date.UTC(2026, 0, 1, 0, 0, s)).toISOString();
  const call = (/** @type {string} */ name, /** @type {object} */ input, /** @type {number} */ s, id = `t${s}`) =>
    `${JSON.stringify({ type: 'assistant', timestamp: at(s), message: { content: [{ type: 'tool_use', id, name, input }] } })}\n`;
  const send = (/** @type {string} */ to, /** @type {number} */ s) => call('SendMessage', { to, message: 'x' }, s);
  const result = (/** @type {number} */ s, /** @type {string} */ text, extra = {}) => `${JSON.stringify({ type: 'user', timestamp: at(s),
    ...extra, message: { content: [{ type: 'tool_result', tool_use_id: `t${s}`, content: [{ type: 'text', text }] }] } })}\n`;
  const launch = (/** @type {string} */ name, /** @type {string} */ agent, /** @type {number} */ s) => call('Agent', { name, prompt: 'x' }, s) +
    result(s, `Async agent launched successfully. (internal)\nagentId: ${agent} (internal ID)\noutput_file: x`);
  const seen = (/** @type {string} */ text) => {
    const file = path.join(dir, 'seen.jsonl');
    writeFileSync(file, text);
    return messageWatch(file, 'a1', Date.parse(at(10)))();
  };

  // The launch lies far back in a long session.
  const filler = `${JSON.stringify({ type: 'system', text: 'x'.repeat(5 * 1024 * 1024) })}\n`;
  writeFileSync(main, launch('fixer', 'a1', 1) + launch('other', 'a2', 2) + filler + send('fixer', 5) + send('other', 20));
  appendFileSync(transcript, `\n${JSON.stringify({ type: 'user', timestamp: at(10), message: { content: 'x' } })}\n`);
  const began = Date.now();
  let answered = false;
  const waiting = hold({ ...payload(['b1']), transcript_path: main }, { holdMs: 60000, pollMs: 10 })
    .then((r) => { answered = true; return r; });
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(answered, false); // heard already; for another agent
  appendFileSync(main, send('fixer', 30));
  assert.match(await waiting, /新消息/);
  assert.ok(Date.now() - began < 30000);

  assert.equal(seen(launch('fixer', 'a1', 1) + send('fixer [3fa9c1]', 20)), true);
  assert.equal(seen(call('Agent', { name: 'fixer' }, 1) + result(1, 'x', { toolUseResult: { agentId: 'a1' } }) + send('fixer', 20)), true);
  // The name went to a newer agent: only the id still means this one. And the other way round.
  assert.equal(seen(launch('fixer', 'a1', 1) + launch('fixer', 'a2', 2) + send('fixer', 20)), false);
  assert.equal(seen(launch('fixer', 'a1', 1) + launch('fixer', 'a2', 2) + send('a1', 20)), true);
  assert.equal(seen(launch('fixer', 'a2', 1) + launch('fixer', 'a1', 2) + send('fixer', 20)), true);
  // A name taken over only after the message was sent.
  assert.equal(seen(launch('fixer', 'a1', 1) + send('fixer', 20) + launch('fixer', 'a2', 25)), true);
  assert.equal(seen(send('fixer', 20)), false);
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
