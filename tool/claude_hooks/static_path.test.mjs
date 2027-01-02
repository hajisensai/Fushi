import assert from 'node:assert/strict';
import { test } from 'node:test';

import { staticPathCommand, staticPathToolInput } from './static_path.mjs';

const CWD = 'D:\\APP\\vs_claude_code\\fushi\\.claude\\worktrees\\x';
const rewritten = (command, env) => staticPathCommand(command, CWD, env);

test('a cd to where the session is goes, in every spelling', () => {
  for (const cd of [
    'cd "D:/APP/vs_claude_code/fushi/.claude/worktrees/x" && ',
    'cd /d/APP/vs_claude_code/fushi/.claude/worktrees/x/; ',
    "cd 'D:\\APP\\vs_claude_code\\fushi\\.claude\\worktrees\\x' && ",
  ]) assert.equal(rewritten(`${cd}git status --short`), 'git status --short');
  const elsewhere = 'cd D:/APP/vs_claude_code/fushi && git status';
  assert.equal(rewritten(elsewhere), elsewhere);
});

test('path shorthand is written out', () => {
  assert.equal(rewritten('J=C:/Users/wrds/scratch; python "$J/x.py" ${J}/out.txt'),
    'python "C:/Users/wrds/scratch/x.py" C:/Users/wrds/scratch/out.txt');
  assert.equal(rewritten('cd /d/APP/vs_claude_code/fushi/.claude/worktrees/x && S=D:/a; cat $S/b'), 'cat D:/a/b');
  assert.equal(rewritten('J=D:/a; echo $J $JX'), 'echo D:/a $JX');
  assert.equal(rewritten("S=D:/a; cat > $S/b <<'E'\nx\nE"), "cat > D:/a/b <<'E'\nx\nE");
});

test('what is not equivalent stays', () => {
  for (const command of [
    'J=D:/a; export J; python x.py', // a child reads it
    "J=D:/a; echo '$J'", // literal in single quotes
    'J=D:/a; J=D:/b; echo $J', // assigned twice
    'J="D:/my dir"; ls "$J"', // the value would need quotes
    'J=$(pwd); echo $J', // only the shell knows it
    'FOO=1 python x.py', // the environment of one command
    'J=D:/a', // nothing to put it into
    'J=D:/a; for f in $J/*; do J=x; done', // assigned again in the loop
    'J=D:/a/; echo ${J%/}', 'J=D:/a; echo ${#J}', // needs the variable itself
    'J=D:/a; echo \\$J', // no use of it
    "J=D:/a; cat <<'E'\n$J\nE", 'J=D:/a; cat <<\\E\n$J\nE', // literal in the heredoc
  ]) assert.equal(rewritten(command), command, command);
  // Inherited, so exported: the program it starts reads the new value.
  const path = 'PATH=/opt/bin; tool $PATH';
  assert.equal(rewritten(path, { Path: 'x' }), path);
});

test('only Bash calls, with their other fields', () => {
  const payload = { tool_name: 'Bash', cwd: CWD, tool_input: { command: 'J=D:/a; ls $J', description: 'List' } };
  assert.deepEqual(staticPathToolInput(payload), { command: 'ls D:/a', description: 'List' });
  for (const other of [
    { ...payload, tool_name: 'PowerShell' }, { ...payload, tool_input: { command: 'git status' } }, { ...payload, tool_input: {} }, {}, null,
  ]) assert.equal(staticPathToolInput(other), null);
});
