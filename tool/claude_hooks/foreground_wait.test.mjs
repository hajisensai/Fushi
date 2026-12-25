import assert from 'node:assert/strict';
import { test } from 'node:test';

import { foregroundWait } from './foreground_wait.mjs';

const bash = (command, more = {}) => foregroundWait('Bash', { command, timeout: 270000, ...more });

// Shapes taken from subagent transcripts of 2026-12-24/25.
test('polling and long sleeps in the foreground are waits', () => {
  for (const c of [
    `S=C:/s; timeout 240 bash -c "until grep -q '^t1 exit=' $S/t1.log; do sleep 20; done"; tail -n 40 $S/t1.log`,
    'until [ -f a.done ]; do sleep 10; done',
    'while ! curl -s localhost:1; do\n  sleep 2\ndone',
    `for i in $(seq 23); do grep -q 'exit=' a.log && break; sleep 10; done; tail a.log`,
    'for i in 1 2 3 4; do [ -s f ] && break; sleep 15; done; wc f',
    'for i in {1..9}; do x; sleep 5; done',
    'sleep 172; tail -n 3 a.log',
    'cd x && sleep 2m',
    'timeout 100 sleep 90; grep x a.log',
    `ssh host "while pgrep x; do sleep 5; done"`,
    "cat > a.py <<'E'\nx\nE\nuntil test -f b; do sleep 5; done",
  ]) assert.ok(bash(c) > 30, c);
  assert.ok(foregroundWait('PowerShell', { command: 'while (-not (Test-Path x)) { Start-Sleep 5 }' }) > 30);
  assert.ok(foregroundWait('PowerShell', { command: 'Start-Sleep -Seconds 60; gc x' }) > 30);
});

test('short waits, text, per-item pauses and detached waits are not', () => {
  for (const c of [
    'server & sleep 5; curl localhost:1',
    'for i in 1 2 3 4 5; do curl -s localhost:1 && break; sleep 1; done',
    'timeout 20 bash -c "until curl -s localhost:1; do sleep 1; done"',
    "cat > w.sh <<'E'\nuntil test -f b; do sleep 60; done\nE",
    `grep -n "until x; do sleep 60; done" docs/a.md`,
    `git commit -m "no more: until x; do sleep 60; done"`,
    'git ls-files | while read -r f; do x "$f"; sleep 1; done',
    '(sleep 100; kill $pid) & run_it',
    '{ sleep 100; kill $pid; } > /dev/null 2>&1 & run_it',
    'while sleep 60; do date; done & run_it',
    'sleep 300 & run_it',
    'python -c "import time; time.sleep(99)"',
    'grep -rn sleep lib',
  ]) assert.equal(bash(c), null, c);
  assert.equal(bash('until x; do sleep 60; done', { run_in_background: true }), null);
  assert.equal(bash('until x; do sleep 1; done', { timeout: 15000 }), null);
  assert.equal(foregroundWait('PowerShell', { command: 'Start-Sleep 5; gc x' }), null);
  assert.equal(foregroundWait('PowerShell', { command: "'while(1){Start-Sleep 60}' | Out-File a.ps1" }), null);
});
