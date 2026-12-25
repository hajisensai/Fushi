import assert from 'node:assert/strict';
import { appendFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';

import { ending, hold, launched } from './subagent_hold_stop.mjs';

function scene(t, ids) {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'hold-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const files = Object.fromEntries(ids.map((id) => [id, path.join(dir, `${id}.output`)]));
  const rows = ids.map((id) => {
    writeFileSync(files[id], 'working\n');
    return JSON.stringify({ type: 'user', message: { content: [{ type: 'tool_result',
      content: `Command running in background with ID: ${id}. Output is being written to: ${files[id]}. You will be notified` }] } });
  });
  const transcript = path.join(dir, 'agent.jsonl');
  writeFileSync(transcript, `${rows.join('\n')}\n{"half`);
  const payload = (tasks) => ({ agent_id: 'a1', agent_transcript_path: transcript,
    background_tasks: tasks.map((id) => ({ id, type: 'shell', status: 'running' })) });
  return { files, payload, transcript };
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

test('a foreground command moved to the background is its own too', () => {
  for (const how of ['did not complete within its 170s timeout and was moved to the background (ID: b7)',
    'was moved to the background (ID: b7) after running for 12.5s']) {
    const said = `Command ${how}. Output is being written to: C:\\t\\b7.output. You will be notified`;
    const row = JSON.stringify({ type: 'user', message: { content: [{ type: 'tool_result', content: said }] } });
    assert.deepEqual([...launched(row)], [['b7', 'C:\\t\\b7.output']], how);
  }
});
