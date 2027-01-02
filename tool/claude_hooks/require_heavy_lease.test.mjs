import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { test } from 'node:test';

import { checkoutOf, dartOf, directReason, routeFor, schedulerOf } from './heavy_exec.mjs';
import { LIST } from './heavy_guest.mjs';
import { answer, answerBesideOldHooks, bareHeavyRuns, findBareHeavyCommand, rerouted, splitSegments } from './require_heavy_lease.mjs';
import { slicedToolInput } from './subagent_wait_slice.mjs';

// Model a fresh agent command, not a subprocess of this test's lease or CI.
const agentEnv = Object.fromEntries(Object.entries(process.env)
  .filter(([k]) => !/^(CI|FUSHI_HEAVY|FUSHI_HEAVY_LEASE|DIST_CHECKOUT)$/i.test(k)));

test('bare heavy flutter / gradle runs are caught', () => {
  for (const cmd of [
    'flutter test test/a_test.dart --no-pub',
    'cd fushi && flutter analyze --no-pub',
    '& D:\\flutter\\bin\\flutter.bat test test/x_test.dart',
    '"D:/flutter/bin/flutter" --no-color build windows',
    'fvm flutter test',
    'HTTPS_PROXY=http://x flutter test test/y_test.dart | tail -5',
    '.\\gradlew.bat :app:assembleRelease',
    'cd android; ./gradlew assembleDebug',
    'dart analyze lib/src/storage test/storage',
    'dart fushi/tool/analyze.dart -- flutter analyze lib',
    '/d/flutter_sdk/flutter_3.50.0/bin/dart analyze test/sync lib/src/sync',
    '& D:\\flutter\\bin\\dart.bat analyze --fatal-infos',
    'cd fushi && dart --suppress-analytics analyze lib/main.dart',
    'dart test test/a_test.dart',
    'cargo build --release',
    'cargo build --profile release -p fushi_fsrs',
    'cd native/fushi_fsrs && cargo test',
    'cargo test --profile quick --lib',
    'cargo test --release sync2',
    // An edit loop's too: rustc beside the scheduler is rustc it cannot count.
    'cargo build',
    'cargo build --profile quick -p fushi_fsrs',
    'cargo check',
    'cargo clippy --all-targets',
    'cargo run --bin x',
    'cargo test --profile quick --lib sync2::tests',
    'cargo test -p fushi_fsrs --features id_audit causal 2>&1 | tail -5',
    'cmake --build build --config Release',
    'ctest --test-dir build --output-on-failure 2>&1 | tail',
    'bash native/fushidicts/tests/run_all.sh',
    'powershell -ExecutionPolicy Bypass -File native/fushi_fsrs/build_windows_dll.ps1',
    '& .\\native\\fushi_fsrs\\build_windows_dll.ps1 -IdAudit',
    'cd native/fushi_fsrs && ./build_linux_so.sh',
    'timeout -k 5 240 flutter test test/a_test.dart',
    'time (flutter analyze)',
    'if flutter test a_test.dart; then echo ok; fi',
  ]) {
    assert.notEqual(findBareHeavyCommand(cmd), null, cmd);
  }
});

test('wrapped, self-leasing, light or unrelated commands pass', () => {
  for (const cmd of [
    'dart tool/heavy.dart -- flutter test test/a_test.dart --no-pub',
    'dart tool/pre_push_check.dart',
    'dart tool/flutter_test_failures.dart --output-dir=x',
    'flutter pub get',
    'flutter --version',
    'dart tool/heavy.dart -- dart analyze lib/src/storage',
    'dart format lib/a.dart',
    'dart run tool/i18n_sync.dart --sort',
    // One step of an edit loop, which compiles nothing.
    'ctest --test-dir build -R dict_upgrade',
    'cmake -S . -B build',
    'flutter test --help',
    // They enter the scheduler by themselves.
    'bash tool/rust_test.sh fushi_fsrs',
    'powershell -File tool/native_libs.ps1',
    'bash native/fushi_fsrs/verify_abi.sh',
    'grep -n "dart analyze" docs/agent/build.md',
    'grep -n "flutter test" docs/agent/fast-workflow.md',
    'echo flutter test',
    'git commit -m "flutter test fix"',
    '',
    // Quoted search patterns are arguments, not segments (2026-11-21 audit).
    'grep -n "flutter build apk\\|flutter build appbundle\\|doNotStrip" .github/workflows/*.yml | head',
    'grep -oE "FLUTTER TEST VERDICT: FAILED[^(]*" $S/o1.log; echo done',
    "grep -n 'gradlew assembleRelease|flutter test' docs/agent/build.md",
    'git log -1 --format="%H; flutter test" origin/develop',
    // Heredoc bodies are data written to a file, not commands.
    "cat > x.py <<'EOF'\nimport subprocess\n# flutter test test/a_test.dart\nEOF\npython -I x.py",
  ]) {
    assert.equal(findBareHeavyCommand(cmd), null, cmd);
  }
});

test('real runs after quotes or heredocs are still caught', () => {
  for (const cmd of [
    'grep -c "x|y" a.txt; flutter test test/a_test.dart',
    "cat > x.txt <<'EOF'\nhello\nEOF\nflutter analyze --no-pub",
    '"C:/Program Files/flutter/bin/flutter" test test/a_test.dart',
    'echo "a;b" && ./gradlew assembleDebug',
    // A mention of heavy.dart elsewhere in the line used to exempt it all.
    'grep -n heavy.dart docs/agent/heavy-lease.md; flutter test test/a_test.dart',
    'dart tool/heavy.dart -- flutter analyze && flutter test test/a_test.dart',
  ]) {
    assert.notEqual(findBareHeavyCommand(cmd), null, cmd);
  }
});

test('splitSegments keeps quoted separators inside their segment', () => {
  assert.deepEqual(splitSegments('a "b|c" && d \'e;f\' ; g'), ['a "b|c"', "d 'e;f'", 'g']);
  assert.deepEqual(splitSegments("cat <<EOF\nx | y\nEOF\nz"), ['cat <<EOF', 'z']);
});

test('a bare run is rerouted in place; the rest of the line stays as typed', () => {
  const runner = 'R.mjs';
  const n = 'node "R.mjs"';
  for (const [from, to] of [
    ['flutter test a_test.dart', `${n} flutter test a_test.dart`],
    ['cd fushi && A=1 flutter test a_test.dart 2>&1 | tail -5', `cd fushi && A=1 ${n} flutter test a_test.dart 2>&1 | tail -5`],
    ['& D:\\flutter\\bin\\flutter.bat test x', `& ${n} D:\\flutter\\bin\\flutter.bat test x`],
    ['(cd a; flutter analyze) && ./gradlew :app:x', `(cd a; ${n} flutter analyze) && ${n} ./gradlew :app:x`],
    ['(flutter analyze)', `(${n} flutter analyze)`],
    ['timeout 9 "C:/Program Files/f/flutter" build windows', `timeout 9 ${n} "C:/Program Files/f/flutter" build windows`],
    ['cat <<EOF\nflutter test\nEOF\ncargo test', `cat <<EOF\nflutter test\nEOF\n${n} cargo test`],
  ]) {
    assert.equal(rerouted(from, { runner }), to);
    assert.equal(rerouted(to, { runner }), null, `twice: ${to}`);
  }
});

test('the answer replaces only the command', () => {
  const input = { command: 'flutter test a_test.dart', timeout: 1000, description: 'd' };
  const main = answer({ tool_name: 'Bash', cwd: 'D:/x', tool_input: input }).hookSpecificOutput;
  assert.equal(main.permissionDecision, undefined);
  assert.equal(main.updatedInput.timeout, 1000);
  assert.equal(main.updatedInput.description, 'd');
  assert.match(main.updatedInput.command, /^node ".*\/heavy_exec\.mjs" flutter test a_test\.dart$/);
  const agent = { tool_name: 'Bash', cwd: 'D:/x', agent_id: 'a1', tool_input: input };
  assert.match(answer(agent).hookSpecificOutput.updatedInput.command, /heavy_exec\.mjs" flutter/, 'a subagent queues like anyone else (BUG-6994)');
  assert.match(answer({ ...agent, tool_input: { command: 'dart tool/heavy.dart -- true; flutter test a_test.dart' } })
    .hookSpecificOutput.updatedInput.command, /^dart tool\/heavy\.dart -- true; node ".*\/heavy_exec\.mjs" flutter test a_test\.dart$/);
  assert.equal(answer({ tool_name: 'Read', tool_input: { command: 'flutter test' } }), null);
});

test('next to the hooks of old settings, which would race with it, only what they leave alone is rewritten', () => {
  const at = { tool_name: 'Bash', cwd: 'D:/x', agent_id: 'a1' };
  const says = (tool_input) => answerBesideOldHooks({ ...at, tool_input })?.hookSpecificOutput;
  for (const [tool_input, sent] of [
    [{ command: 'flutter test a_test.dart', timeout: 600000 }, 'flutter test a_test\\.dart'],
    [{ command: 'cd /d/x && flutter test a_test.dart' }, 'flutter test a_test\\.dart'],
    [{ command: 'S=/t/a; flutter test a_test.dart > $S/log' }, 'flutter test a_test\\.dart > /t/a/log'],
  ]) {
    const out = says(tool_input);
    assert.equal(out.permissionDecision, 'deny', tool_input.command);
    // The command as all steps leave it: sent again, none of them touches it.
    assert.match(out.permissionDecisionReason, new RegExp(`：\\nnode ".*/heavy_exec\\.mjs" ${sent}\\n.*install_heavy_hooks\\.mjs --install$`));
  }
  const asked = answerBesideOldHooks({ ...at, tool_input: { command: 'cd /d/x && flutter test' } },
    { inspect: () => ({ notices: [{ question: 'Q?' }] }) });
  assert.equal(asked.systemMessage, 'Q?');
  assert.match(asked.hookSpecificOutput.additionalContext, /Q\?/);
  assert.equal(asked.hookSpecificOutput.permissionDecision, 'deny');
  assert.equal('updatedInput' in asked.hookSpecificOutput, false);
  assert.equal(says({ command: 'PATH=/x; flutter test' }).permissionDecision, 'deny', 'the rewriter of before took the assignment out');
  assert.notEqual(says({ command: 'cd fushi && flutter test' }).updatedInput, undefined);
  assert.equal(says({ command: 'cd /d/x && git status', timeout: 600000 }), undefined, 'theirs alone');
  assert.equal(says({ command: 'cd /d/x && FUSHI_HEAVY=off dart test' }).permissionDecision, 'deny');
});

test("a subagent's heavy.dart run is left as it is: no wait limit (BUG-6994)", () => {
  for (const command of [
    'dart "$W/tool/heavy.dart" -- dart test', 'cd fushi && dart tool/heavy.dart -- flutter test',
  ]) {
    const payload = { tool_name: 'Bash', cwd: '/x', agent_id: 'a1', tool_input: { command } };
    assert.equal(answer(payload), null, command);
    assert.equal(slicedToolInput(payload), null, command);
  }
});

test('the hook writes its answer for a payload on stdin, nothing otherwise', () => {
  const hook = fileURLToPath(new URL('./require_heavy_lease.mjs', import.meta.url));
  const run = (command) =>
    spawnSync(process.execPath, [hook], {
      env: agentEnv,
      input: JSON.stringify({ tool_name: 'Bash', tool_input: { command } }),
      encoding: 'utf8',
    });
  const changed = run('flutter test test/a_test.dart');
  assert.equal(changed.status, 0);
  assert.match(JSON.parse(changed.stdout).hookSpecificOutput.updatedInput.command, /heavy_exec\.mjs" flutter test/);
  const left = run('dart tool/heavy.dart -- flutter test');
  assert.equal(left.status, 0);
  assert.equal(left.stdout, '');
});

const SPELLINGS = JSON.parse(readFileSync(new URL('./heavy_spellings.json', import.meta.url), 'utf8'));
const caught = ({ cmd, powershell }) => rerouted(cmd, { runner: 'R', cwd: os.tmpdir(), powershell });

// The same table holds heavy.dart: fushi/test/tools/heavy_commands_test.dart.
test('every known way to start Dart tests goes through the scheduler, once', () => {
  for (const row of SPELLINGS) {
    const out = caught(row);
    assert.equal(out !== null, row.kind !== null, `${row.cmd} -> ${out}`);
    if (out === null) continue;
    assert.equal(caught({ ...row, cmd: out }), null, `twice: ${out}`);
    // Put in front of the tool, nothing else touched: taken out again it is the line as typed.
    assert.equal(out.replace(/node (["']?)R\1 /g, ''), row.cmd);
    // What the shell then hands to heavy_exec.mjs is one too, whatever the line had in variables.
    const argv = row.runs.split(' ');
    const { checkout } = routeFor(argv, path.dirname(fileURLToPath(import.meta.url)));
    assert.notEqual(checkout, null, row.runs);
  }
});

test('nothing in the registry is without a row that goes wrong when it is taken out', () => {
  const wrong = () => SPELLINGS.some((row) => (caught(row) !== null) !== (row.kind !== null));
  const { dartTests } = LIST;
  assert.equal(wrong(), false);
  const spare = [];
  const without = (what, at, key, left) => {
    const was = at[key];
    if (left === undefined) delete at[key];
    else at[key] = left;
    if (!wrong()) spare.push(what);
    at[key] = was;
  };
  // Every list in it, entry by entry; every switch; every number.
  const each = (what, how) => {
    for (const [key, value] of Object.entries(how)) {
      if (Array.isArray(value)) for (const x of value) without(`${what} ${key} ${x}`, how, key, value.filter((v) => v !== x));
      else if (value === true) without(`${what} ${key}`, how, key, false);
      else if (value > 0) without(`${what} ${key}`, how, key, 0);
    }
  };
  for (const form of dartTests.forms) {
    // `test:test` is not `test`: each of the two spellings is its own.
    without(`${form.exe} ${form.words.join(' ')}`, dartTests, 'forms', dartTests.forms.filter((f) => f !== form));
  }
  for (const part of ['wrappers', 'shells']) {
    for (const [name, how] of Object.entries(dartTests[part])) {
      without(`${part} ${name}`, dartTests[part], name);
      each(name, how);
    }
  }
  for (const o of dartTests.valueOptions) {
    without(`the option ${o}`, dartTests, 'valueOptions', dartTests.valueOptions.filter((v) => v !== o));
  }
  without('the name of a test file', dartTests, 'fileSuffix', '_none.dart');
  // All of them at once: each is to be deleted, or its row is missing.
  assert.deepEqual(spare, []);
  assert.equal(wrong(), false);
});

test('a scheduler switched off on the command line is refused with what to do instead', (t) => {
  const { other } = guestDirs(t);
  const says = (command, more = {}) => answer({ tool_name: 'Bash', cwd: other, tool_input: { command } , ...more })?.hookSpecificOutput;
  for (const command of [
    'FUSHI_HEAVY=off flutter test test/a_test.dart',
    'FUSHI_HEAVY="off" dart test/a_test.dart',
    'env A=1 FUSHI_HEAVY=off dart run test',
    'export FUSHI_HEAVY=off; dart test',
    'export A=1 FUSHI_HEAVY=off && cd x && flutter analyze',
    'FUSHI_HEAVY=off bash -c "flutter build apk"',
    "bash -c 'export FUSHI_HEAVY=off; dart test'",
    'FUSHI_HEAVY=off npm test',
    'FUSHI_HEAVY=off dart tool/heavy.dart -- flutter test',
    'FUSHI_HEAVY=off bash tool/rust_test.sh fushi_fsrs',
    'FUSHI_HEAVY_LEASE=1 dart test',
    'DIST_CHECKOUT=/x dart test',
    'CI=true flutter test',
    // What this hook's own answers tell to send.
    'FUSHI_HEAVY=off node tool/claude_hooks/heavy_exec.mjs dart test',
    'CI=true node "/x y/tool/claude_hooks/heavy_exec.mjs" --wait-max-min=10 dart test',
    'export FUSHI_HEAVY=off; node "$W/tool/claude_hooks/heavy_exec.mjs" flutter analyze',
    'env -S "FUSHI_HEAVY=off dart test"',
    'timeout 60 env FUSHI_HEAVY=off dart test',
    'FUSHI_HEAVY=off bash <<EOF\ndart test\nEOF',
    'echo "dart test" | FUSHI_HEAVY=off bash',
    // In the text a shell is given, whatever way.
    "bash <<'EOF'\nFUSHI_HEAVY=off dart test\nEOF",
    "bash <<'EOF'\ncd x\nCI=true dart test\nEOF",
    'bash <<< "FUSHI_HEAVY=off dart test"',
    'echo "FUSHI_HEAVY=off dart test" | bash',
    'echo FUSHI_HEAVY=off dart test | bash',
    'cat <<EOF | bash\nFUSHI_HEAVY=off dart test\nEOF',
    "printf 'cd x\\nFUSHI_HEAVY=off dart test\\n' | sh",
    "bash <<'EOF'\nbash <<< 'FUSHI_HEAVY=off dart test'\nEOF",
    `FUSHI_HEAVY=off bash -c 'echo "$(dart test)"'`,
    'x=$(FUSHI_HEAVY=off dart test)',
    '(FUSHI_HEAVY=off dart test)',
    // However the word is quoted.
    'env "FUSHI_HEAVY=off" dart test',
    'bash -c "FUSHI_HEAVY=\\"off\\" dart test"',
    // The runner behind node's options, and as a program.
    'FUSHI_HEAVY=off node --no-warnings tool/claude_hooks/heavy_exec.mjs dart test',
    'FUSHI_HEAVY=off node -r ./a.cjs tool/claude_hooks/heavy_exec.mjs --wait-max-min=10 dart test',
    'FUSHI_HEAVY=off tool/claude_hooks/heavy_exec.mjs dart test',
  ]) {
    const out = says(command);
    assert.equal(out?.permissionDecision, 'deny', command);
    assert.match(out.permissionDecisionReason, /绕过调度器[\s\S]*--no-cache[\s\S]*--status/, command);
  }
  for (const command of ["$env:FUSHI_HEAVY = 'off'; dart test", "$env:FUSHI_HEAVY='off'; cd C:\\x\\; dart test"]) {
    assert.equal(says(command, { tool_name: 'PowerShell' })?.permissionDecision, 'deny', command);
  }
  for (const command of [
    'FUSHI_HEAVY=off node a.mjs', 'export FUSHI_HEAVY=off; git status', 'grep FUSHI_HEAVY=off a.md',
    'FUSHI_HEAVY=off dart tool/heavy.dart --status', 'node tool/claude_hooks/heavy_exec.mjs dart test',
    // Named in plain text, and no heavy work.
    'FUSHI_HEAVY=off dart $P probe.dart', 'FUSHI_HEAVY=off dart "$W/tool/x.dart"',
    // No run: the choices about projects, and the runner's file given to something else.
    'FUSHI_HEAVY=off node x/heavy_exec.mjs --projects list', 'FUSHI_HEAVY=off node a.mjs x/heavy_exec.mjs dart test',
    'FUSHI_HEAVY=off node x/heavy_exec.mjs', 'FUSHI_HEAVY=off node --check x/a.mjs',
  ]) assert.equal(says(command), undefined, command);
  for (const command of [
    'echo "FUSHI_HEAVY=off"; dart test', 'export FUSHI_HEAVY=off; unset FUSHI_HEAVY; dart test', 'CI=true npm test',
    'FUSHI_HEAVY=off true; dart test', 'FUSHI_HEAVY=off env FUSHI_HEAVY= dart test',
    // Filled in before the variable is set.
    'FUSHI_HEAVY=off echo $(dart test)',
  ]) assert.notEqual(says(command)?.updatedInput, undefined, command);
  // The session's own environment is the user's, a runner's or a worker's: not touched.
  assert.equal(answer({ tool_name: 'Bash', tool_input: { command: 'FUSHI_HEAVY=off dart test' } }, { env: { CI: 'true' } }), null);
  assert.equal(answer({ tool_name: 'Bash', tool_input: { command: 'dart test' } }, { env: { FUSHI_HEAVY: 'off' } }), null);
});

test("an agent's own script that starts heavy work bare is refused, one that enters or has none is not", (t) => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'heavy script '));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const says = (body, command = 'bash x.sh') => {
    writeFileSync(path.join(dir, 'x.sh'), body);
    return answer({ tool_name: 'Bash', cwd: dir, tool_input: { command } })?.hookSpecificOutput;
  };
  const out = says('set -e\ncd packages/x\nfor f in test/*_test.dart; do\n  dart test "$f"\ndone\n');
  assert.equal(out?.permissionDecision, 'deny');
  assert.match(out.permissionDecisionReason, /x\.sh 第 4 行[\s\S]*dart test/);
  assert.equal(says('dart test\n', `cd '${dir}' && ./x.sh a`)?.permissionDecision, 'deny');
  assert.equal(says('dart test\n', 'nohup bash x.sh > log')?.permissionDecision, 'deny');
  for (const body of ['echo dart test\n', 'dart tool/heavy.dart -- dart test\n', '# dart test\ngit status\n', "cat <<'E'\ndart test\nE\n"]) {
    assert.equal(says(body), undefined, body);
  }
  // One that enters does not switch it off on the way.
  for (const body of [
    'cd x\nFUSHI_HEAVY=off node /w/tool/claude_hooks/heavy_exec.mjs dart test\n',
    'export FUSHI_HEAVY=off\ndart tool/heavy.dart -- dart test\n', '#!/bin/bash\nCI=true flutter test\n',
  ]) {
    const no = says(body);
    assert.equal(no?.permissionDecision, 'deny', body);
    assert.match(no.permissionDecisionReason, /x\.sh 第 2 行[\s\S]*绕过调度器[\s\S]*--no-cache/, body);
  }
  // Set outside the script, it reaches what the script runs.
  const own = 'node /w/tool/claude_hooks/heavy_exec.mjs dart test\n';
  for (const [body, command] of [
    [own, 'FUSHI_HEAVY=off bash x.sh'], [own, 'export FUSHI_HEAVY=off; bash x.sh'], [own, 'CI=true ./x.sh'],
    [own, 'env FUSHI_HEAVY=off nohup bash x.sh > log'], [own, 'bash -c "FUSHI_HEAVY=off bash x.sh"'],
    ['dart tool/heavy.dart -- dart test\n', 'FUSHI_HEAVY=off bash x.sh'],
    ['', `cat > y.sh <<'EOF'\n${own}EOF\nFUSHI_HEAVY=off bash y.sh`],
  ]) assert.match(says(body, command)?.permissionDecisionReason ?? '', /第 1 行[\s\S]*绕过调度器/, command);
  for (const [body, command] of [
    [own, 'export FUSHI_HEAVY=off; unset FUSHI_HEAVY; bash x.sh'], [own, 'FUSHI_HEAVY=off true; bash x.sh'],
    [`unset FUSHI_HEAVY\n${own}`, 'FUSHI_HEAVY=off bash x.sh'], ['echo dart test\n', 'FUSHI_HEAVY=off bash x.sh'],
  ]) assert.equal(says(body, command), undefined, command);
  for (const body of ['node /w/tool/claude_hooks/heavy_exec.mjs dart test\n', 'echo FUSHI_HEAVY=off\ndart tool/heavy.dart -- dart test\n']) {
    assert.equal(says(body), undefined, body);
  }
  // Written by the very command that runs it.
  for (const command of [
    "cat > y.sh <<'EOF'\ncd x\ndart test\nEOF\nbash y.sh", "cat <<'EOF' >./y.sh\nset -e\ndart test\nEOF\nchmod +x y.sh && ./y.sh",
    "tee $S/y.sh <<'EOF'\n#\ndart test\nEOF\nbash -x $S/y.sh",
  ]) assert.match(says('', command)?.permissionDecisionReason, /y\.sh 第 2 行/, command);
  assert.equal(says('', "cat > y.sh <<'EOF'\ndart test\nEOF\nbash z.sh"), undefined);
  assert.equal(says('dart test\n', 'cat x.sh'), undefined);
  assert.equal(says('dart test\n', 'bash -n x.sh'), undefined);
});

test('Codex rewrites only literal single heavy commands and never answers permission requests', () => {
  const hook = fileURLToPath(new URL('./require_heavy_lease.mjs', import.meta.url));
  const payload = (command) => ({
    tool_name: 'Bash', hook_event_name: 'PreToolUse', cwd: process.cwd(), tool_input: { command },
  });
  const run = (p) => {
    const done = spawnSync(process.execPath, [hook, '--codex'], { env: agentEnv, input: JSON.stringify(p), encoding: 'utf8' });
    assert.equal(done.status, 0, done.stderr);
    return done.stdout && JSON.parse(done.stdout).hookSpecificOutput;
  };
  for (const cmd of ['cargo test', 'flutter test "test/a b.dart"', 'node --test', 'npm run build']) {
    const result = run(payload(cmd));
    assert.equal(result.permissionDecision, 'allow');
    assert.equal(result.updatedInput.command, rerouted(cmd));
    assert.equal(rerouted(result.updatedInput.command), null);
  }
  for (const cmd of [
    'cd fushi && flutter test', 'flutter test; echo ok', 'flutter test | tail', 'flutter test >out',
    'X=1 flutter test', 'time flutter test', 'flutter test $(echo a)', 'flutter test "$file"',
    'flutter test\ncargo test', 'cargo test # comment', 'npm run build &', 'node --test *.js',
    'flutter test @args', 'go test -run "Foo|Bar"',
  ]) {
    const result = answer(payload(cmd), { codex: true }).hookSpecificOutput;
    assert.equal(result.permissionDecision, 'deny', cmd);
    assert.equal(result.updatedInput, undefined, cmd);
    assert.ok(result.permissionDecisionReason.endsWith(rerouted(cmd)), cmd);
  }
  assert.equal(run({ ...payload('cargo test'), hook_event_name: 'PermissionRequest' }), '');
  assert.equal(run({ ...payload('cargo test'), tool_name: 'apply_patch' }), '');
  assert.equal(run(payload('git status')), '');
  assert.equal(run(payload('gradle --status')), '');
  assert.equal(run(payload('gradlew --stop')), '');
  if (process.platform === 'win32') assert.equal(run(payload('"make"')), '');
  for (const command of ['"make"', "'pytest'", 'Write-Output ok; "make"']) {
    assert.equal(answer({ ...payload(command),tool_name:'PowerShell' }), null);
  }
  for (const env of [{CI:'true'}, {FUSHI_HEAVY:'off'}, {DIST_CHECKOUT:'here'}, {FUSHI_HEAVY_LEASE:'1'}]) {
    assert.equal(answer(payload('npm test && echo done'), {codex:true, env}), null);
  }
  assert.equal(rerouted('echo "FUSHI_HEAVY=off"; npm test', {runner:'R'}), 'echo "FUSHI_HEAVY=off"; node "R" npm test');
  assert.equal(run(payload('git status # check; flutter test')), '');
  assert.equal(run(payload('# cargo test && node --test')), '');
  assert.equal(run(payload('dart tool/heavy.dart -- flutter test')), '');
});

test('builds and tests in unknown repositories queue with unchanged argv, without upload authority', (t) => {
  const { other } = guestDirs(t);
  const own = checkoutOf(path.dirname(fileURLToPath(import.meta.url)));
  for (const cmd of [
    'flutter analyze lib', 'dart test', 'fvm flutter test', 'cargo build', 'cargo test name',
    'cargo clippy --all-targets', 'ctest --test-dir out', 'cmake --build build', './gradlew test',
    'xcodebuild test', 'npm run typecheck', 'npm --workspace pkg run test', 'pnpm test:core',
    'yarn build', 'node --test test/a.mjs', 'npx vitest run', 'npx playwright test', 'tsc --noEmit',
    'python -I -m pytest -q', 'python3 -m unittest discover', 'py -3 -m pytest', 'pytest tests',
    'uv run pytest', 'go test ./...', 'dotnet test', 'swift build', 'MSBuild.exe solution.sln',
    'ninja -C out', 'make -j4', 'mvn clean package', './mvnw verify', 'bazel test //...',
    '.\\build.cmd', 'cmd /d /c build.cmd', 'bash script/check.sh', './build.sh',
    'pwsh -File tools/build.ps1', 'python tools/check.py --quick', 'python tools/selftest.py -j 4',
    'python tools/build_release.py', 'python tools/gentle.py cmake --build build', 'cmd /c build.cmd', 'cmd //c build.cmd',
    'make', 'make test', 'make -j 4 clean all', 'make -C run', 'make -Crun', 'make -Otarget', 'make run-tests',
    'make CC=gcc', 'make install', 'ninja', 'ninja -C out test', 'gradle :app:build -x run', 'gradle -Pname=x test',
    'npm run build:prod', 'npm run build:ui', 'npm run build:server', 'npm run test:unit', 'npm -w pkg run test',
    'npm run test -w pkg', 'npm test -- --watch=false', 'npm test -- -w 4', 'npx jest -w 4', 'npx turbo run build --ui=stream',
    'mvn -pl run package',
  ]) {
    const out = rerouted(cmd, { runner: 'R', cwd: other });
    assert.equal(out, 'node "R" ' + cmd, cmd);
    assert.equal(rerouted(out, { cwd: other }), null, cmd);
    assert.deepEqual(routeFor(cmd.split(' '), other), { checkout: own, workspace: true }, cmd);
  }
  for (const cmd of ['node -e "test"', 'npm install', 'npm run deploy', 'npm run dev', 'npm run test --watch',
    'node --test --test-reporter spec --watch', 'npx prettier file', 'go env', 'python tool.py test',
    'echo npm test', 'yarn add build', 'pytest --collect-only', 'cargo fmt', 'git push', 'make --version',
    'npm run test:watch', 'npm run build:watch', 'pnpm build:watch', 'npm run test:ui', 'yarn test:e2e:ui', 'npm run test-watch',
    'npm run build:serve', 'npm run build -- -w', 'pnpm build -w', 'npm test -- --ui', 'npx tsc -w', 'tsc -w', 'tsc --watch',
    'npx vitest watch', 'npx vitest --ui', 'npx playwright test --ui', 'npx playwright test --debug', 'npx jest --watchAll',
    'node --test --watch-path=src', './run_tests.sh --watch',
    'make run', 'make serve', 'make dev', 'make -j4 dev', 'make docs-serve', 'make run-server', 'make build run',
    'make clean', 'make -n', 'make -Bn all', 'make --dry-run all', 'make clean >out', 'ninja -t clean', 'ninja -C out clean',
    'gradle -t test', './gradlew --continuous test', './gradlew :app:bootRun', 'mvn package spring-boot:run',
    'echo build.cmd', 'python tools/check.py --help', 'pwsh -Command "Get-Content build.ps1"']) {
    assert.equal(rerouted(cmd, { cwd: other }), null, cmd);
  }
});

test('cloud self-admitting tools get only the session environment, never a second admission', () => {
  const runner = 'R';
  for (const cmd of [
    'dart tool/heavy.dart -- flutter test', 'dart tool/dist_test.dart test/a_test.dart',
    'dart fushi/tool/local_gate.dart --pr=1', 'bash tool/rust_test.sh fushi_a',
    'bash tool/native_libs.sh', 'bash ci/comprehensive-integration-test.sh',
  ]) {
    assert.equal(rerouted(cmd, { runner }), null, cmd);
    const changed = rerouted(cmd, { runner, session: true });
    assert.equal(changed, 'node "R" --session-env ' + cmd, cmd);
    assert.equal(rerouted(changed, { runner, session: true }), null, cmd);
  }
  assert.equal(rerouted('dart tool/heavy.dart --status', { session: true }), null);
  assert.equal(rerouted('flutter test test/foo.dart', { runner, session: true }), 'node "R" flutter test test/foo.dart');
});

test('each declared guest is recognized independently of its directory, stopping at a nested checkout', (t) => {
  for (const repo of LIST.guests) {
    const root = mkdtempSync(path.join(os.tmpdir(), 'test guest '));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    for (const name of [...repo.markers, '.git', 'nested/.git']) {
      const file = path.join(root, name);
      mkdirSync(path.dirname(file), { recursive: true });
      writeFileSync(file, '');
    }
    for (const command of [
      ...repo.dart.map((v) => ['dart', v]),
      ...repo.npm.map((s) => ['npm', 'run', s]),
      ...repo.cargo.map((v) => ['cargo', v]),
    ]) {
      assert.equal(routeFor(command, root).workspace, false);
      assert.ok(routeFor(command, root).checkout);
      assert.deepEqual(routeFor(command, path.join(root, 'nested')).workspace, true);
      assert.notEqual(rerouted(command.join(' '), { cwd: root }), null);
    }
  }
});

// A checkout whose `dart` is a script that says how it was started.
function fakeCheckout(t) {
  const root = mkdtempSync(path.join(os.tmpdir(), 'heavy exec '));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const sdk = path.join(root, 'sdk');
  const bin = path.join(sdk, 'bin', 'cache', 'dart-sdk', 'bin');
  mkdirSync(bin, { recursive: true });
  mkdirSync(path.join(root, 'fushi', 'tool', 'test_flow'), { recursive: true });
  mkdirSync(path.join(root, '.dart_tool'));
  mkdirSync(path.join(root, 'native', 'a b'), { recursive: true });
  writeFileSync(path.join(root, 'fushi', 'tool', 'heavy.dart'), '');
  writeFileSync(path.join(root, '.dart_tool', 'package_config.json'), JSON.stringify({ flutterRoot: pathToFileURL(sdk).href }));
  writeFileSync(path.join(bin, process.platform === 'win32' ? 'dart.exe' : 'dart'), '');
  return root;
}

test('heavy_exec finds the checkout from where it runs, and runs the command itself where there is none', (t) => {
  const root = fakeCheckout(t);
  const inside = path.join(root, 'native', 'a b');
  assert.equal(checkoutOf(inside), root);
  assert.equal(checkoutOf(os.tmpdir()), null);
  assert.ok(dartOf(root).startsWith(path.join(root, 'sdk')));
  assert.equal(directReason(['flutter', 'test'], root, {}), null);
  for (const env of [{ CI: 'true' }, { FUSHI_HEAVY: 'off' }, { FUSHI_HEAVY_LEASE: 'x' }, { DIST_CHECKOUT: '/c' }]) {
    assert.notEqual(directReason(['flutter', 'test'], root, env), null, JSON.stringify(env));
  }
  assert.notEqual(directReason(['flutter', 'test'], null, {}), null);
  // A checkout from before native builds were known would book this one as an app build, and queue it.
  assert.notEqual(directReason(['cargo', 'test'], root, {}), null);
  writeFileSync(path.join(root, 'fushi', 'tool', 'test_flow', 'heavy_commands.dart'), '');
  assert.equal(directReason(['cargo', 'test'], root, {}), null);
});

test('fvm in a Fushi checkout goes the way of the command without it', (t) => {
  const root = fakeCheckout(t);
  const inside = path.join(root, 'fushi');
  const { other } = guestDirs(t);
  const own = checkoutOf(path.dirname(fileURLToPath(import.meta.url)));
  for (const cmd of ['flutter test a_test.dart', 'flutter analyze', 'dart analyze', 'dart test']) {
    const words = cmd.split(' ');
    assert.deepEqual(routeFor(words, inside), { checkout: root, workspace: false }, cmd);
    assert.deepEqual(routeFor(['fvm', ...words], inside), { checkout: root, workspace: false }, `fvm ${cmd}`);
    assert.deepEqual(routeFor(['fvm', ...words], other), { checkout: own, workspace: true }, `outside: fvm ${cmd}`);
  }
});

test('heavy_exec keeps the arguments, directory, environment, streams and exit code', (t) => {
  const root = fakeCheckout(t);
  const runner = fileURLToPath(new URL('./heavy_exec.mjs', import.meta.url));
  const say = 'process.stdin.on("data", (d) => { console.log(JSON.stringify([process.argv.slice(2), process.cwd(), process.env.SEEN, String(d)])); process.exit(7); })';
  const script = path.join(root, 'say it.cjs');
  writeFileSync(script, say);
  const cwd = path.join(root, 'native', 'a b');
  const args = ['--x=1 2', 'a"b', '', '%PATH%x', 'c&d'];
  // FUSHI_HEAVY=off: the command itself, which is what the scheduler is handed too.
  const done = spawnSync(process.execPath, [runner, '--wait-max-min=10', process.execPath, script, ...args], {
    cwd, encoding: 'utf8', input: 'in', env: { ...process.env, FUSHI_HEAVY: 'off', SEEN: 'yes' },
  });
  assert.equal(done.status, 7, done.stderr);
  assert.deepEqual(JSON.parse(done.stdout), [args, cwd, 'yes', 'in']);
  if (process.platform === 'win32') {
    // `flutter`, `.\gradlew`: batch files, found without their extension.
    writeFileSync(path.join(cwd, 'tool x.bat'), '@echo off\r\necho [%~1] [%~2]\r\nexit /b 5\r\n');
    const bat = spawnSync(process.execPath, [runner, '.\\tool x', 'one two', 'c&d'], {
      cwd, encoding: 'utf8', env: { ...process.env, FUSHI_HEAVY: 'off' },
    });
    assert.equal(bat.status, 5, bat.stderr);
    assert.match(bat.stdout, /^\[one two\]/);
  }
  const missing = spawnSync(process.execPath, [runner, 'no-such-command-here'], {
    cwd, encoding: 'utf8', env: { ...process.env, FUSHI_HEAVY: 'off' },
  });
  assert.equal(missing.status, 127);
});

/** A directory with a checkout of the first registered repository, a worktree of it, and an unregistered one. */
function guestDirs(t) {
  const tmp = mkdtempSync(path.join(os.tmpdir(), 'heavy_guest_'));
  t.after(() => rmSync(tmp, { recursive: true, force: true }));
  const put = (file, text = '') => {
    mkdirSync(path.dirname(path.join(tmp, file)), { recursive: true });
    writeFileSync(path.join(tmp, file), text);
  };
  for (const dir of ['main', 'wt']) for (const m of LIST.guests[0].markers) put(`${dir}/${m}`);
  put('main/.git/HEAD');
  put('wt/.git', 'gitdir: ../main/.git/worktrees/wt');
  put('other/.git/HEAD');
  const at = (dir) => path.join(tmp, dir).replace(/\\/g, '/');
  return { main: at('main'), wt: at('wt'), other: at('other') };
}

test('every checkout admits Cargo builds, only registered ones admit gate scripts', (t) => {
  const { main, wt, other } = guestDirs(t);
  const heavy = (cmd, cwd) => findBareHeavyCommand(cmd, cwd) !== null;
  for (const cmd of [
    'cargo check --workspace',
    'cargo clippy --all-targets -- -D warnings',
    'cargo test -p fl_engine probe -- --nocapture 2>&1 | tail',
    'cargo t --test probe case',
    'cd crates/fl_engine && cargo build',
    'FL_X=1 cargo run -p fl_host',
    'node tools/local_gate.mjs --quick',
    'node ./tools/preverify.mjs',
  ]) {
    assert.ok(heavy(cmd, main), cmd);
    assert.ok(heavy(cmd, wt), `worktree: ${cmd}`);
    assert.equal(heavy(cmd, other), !cmd.startsWith('node '), `unregistered: ${cmd}`);
  }
  for (const cmd of ['cargo fmt --check', 'cargo --version', 'cargo test --help', 'node tools/other.mjs', 'node -e 1']) {
    assert.ok(!heavy(cmd, main), cmd);
  }
  // By what the command is about, wherever it is typed.
  for (const cmd of [
    `cd ${wt} && cargo check`,
    `cd "${wt}"; cd crates; cargo check`,
    `cargo check --manifest-path ${wt}/Cargo.toml`,
    `cargo test --manifest-path="${wt}/Cargo.toml" probe`,
    `node ${wt}/tools/local_gate.mjs`,
    // Only the shell knows where: heavy_exec.mjs looks again.
    'cd "$WT" && cargo check',
    'cargo check --manifest-path $WT/Cargo.toml',
  ]) {
    assert.ok(heavy(cmd, other), cmd);
  }
  assert.ok(heavy(`cargo check --manifest-path ${other}/Cargo.toml`, main));
  assert.ok(heavy(`cd ${other} && cargo check`, main));
  assert.equal(routeFor(['cargo', 'check', '--manifest-path', `${other}/Cargo.toml`], main).workspace, true);
  if (process.platform === 'win32') {
    const msys = wt.replace(/^([A-Za-z]):/, (_, d) => `/${d.toLowerCase()}`);
    assert.ok(heavy(`cd ${msys} && cargo check`, other), 'as Git Bash writes a path');
  }
  const out = answer({ tool_name: 'Bash', cwd: wt, tool_input: { command: 'cargo check' } });
  assert.match(out.hookSpecificOutput.updatedInput.command, /^node ".*heavy_exec\.mjs" cargo check$/);
});

test('only registered guests and Fushi may use the snapshot path', (t) => {
  const { main, wt, other } = guestDirs(t);
  const own = checkoutOf(path.dirname(fileURLToPath(import.meta.url)));
  assert.ok(own !== null);
  assert.equal(schedulerOf(['cargo', 'test', 'probe'], wt), own);
  assert.equal(schedulerOf(['cargo', 'check', '--manifest-path', `${main}/Cargo.toml`], own), own);
  assert.equal(schedulerOf(['node', 'tools/local_gate.mjs'], main), own);
  assert.deepEqual(routeFor(['cargo', 'test'], other), { checkout: own, workspace: true });
  assert.deepEqual(routeFor(['cargo', 'test'], wt), { checkout: own, workspace: false });
  assert.equal(schedulerOf(['cargo', 'test'], own), own);
  // An edit loop compiles too: within the machine's compiler threads.
  assert.equal(schedulerOf(['cargo', 'check'], own), own);
  // The hook of a checkout from before this: no scheduler that could.
  assert.equal(schedulerOf(['cargo', 'test'], wt, other), null);
  assert.equal(directReason(['cargo', 'test'], own, { FUSHI_HEAVY_LEASE: '1' }), 'inside a scheduled run');
});

test('a variable the command does not use leaves it as it was typed: another project can still be asked about', () => {
  const literal = (command) => bareHeavyRuns(command, '/elsewhere').map((r) => [r.words.join(' '), r.literal]);
  for (const line of ['cargo test', 'X=1; cargo test', 'export X="a b"; cargo test "a b"', 'X=1; cargo test "$Y"']) {
    const [[, was]] = literal(line);
    assert.equal(was, true, line);
  }
  // What the shell makes of it is not what was typed.
  assert.deepEqual(literal('C=cargo; $C test'), [['cargo test', false]]);
});

test('variables holding heavy.dart or scheduler runners are not double-wrapped, while cleared variables and bypasses are still caught', () => {
  const runner = 'R';
  for (const cmd of [
    'HEAVY="dart tool/heavy.dart --"; $HEAVY flutter test test/a_test.dart',
    'HEAVY="dart tool/heavy.dart --"\nfor f in test/a_test.dart test/b_test.dart; do\n  $HEAVY flutter test "$f" --no-pub\ndone',
    'HEAVY="dart tool/heavy.dart --no-cache --"; ${HEAVY} flutter test test/a_test.dart',
    'export HEAVY="dart tool/heavy.dart --"; bash -c \'$HEAVY flutter test test/a_test.dart\'',
    'HEAVY="dart tool/heavy.dart --"; bash -c "$HEAVY flutter test test/a_test.dart"',
    'HEAVY="$DART tool/heavy.dart --"; $HEAVY flutter test test/a_test.dart',
    'HEAVY="node tool/claude_hooks/heavy_exec.mjs"; $HEAVY flutter test test/a_test.dart',
    'HEAVY="node tool/claude_hooks/heavy_client.mjs heavy --"; $HEAVY flutter test test/a_test.dart',
    'HEAVY="fushi/.dart_tool/client-heavy-0123456789abcdef01234567 --"; $HEAVY flutter test test/a_test.dart',
    'H=tool/heavy.dart; dart "$H" -- flutter test test/a_test.dart',
    'H="dart tool/heavy.dart"; $H -- test/a_test.dart',
  ]) {
    assert.equal(rerouted(cmd, { runner }), null, cmd);
  }
  // In a cloud session, a heavy.dart variable gets --session-env on the outer invocation, not heavy_exec inside it.
  assert.equal(
    rerouted('HEAVY="dart tool/heavy.dart --"; $HEAVY flutter test test/a_test.dart', { runner, session: true }),
    'HEAVY="dart tool/heavy.dart --"; node "R" --session-env $HEAVY flutter test test/a_test.dart',
  );
  // Once cleared, overwritten, shadowed by a loop variable, or unexported into a single-quoted subshell, it is caught.
  for (const cmd of [
    'H="dart tool/heavy.dart --"; unset H; $H flutter test test/a_test.dart',
    'H="dart tool/heavy.dart --"; H=""; $H flutter test test/a_test.dart',
    'H="dart tool/heavy.dart --"; for H in "" sudo; do $H flutter test test/a_test.dart; done',
    'H="dart tool/heavy.dart --"; bash -c \'$H flutter test test/a_test.dart\'',
    'SUDO=sudo; $SUDO dart test/a_test.dart',
    '$SUDO dart test/a_test.dart',
  ]) {
    assert.notEqual(rerouted(cmd, { runner }), null, cmd);
  }
  // A run a variable holds, whole or its tool alone.
  for (const [cmd, want] of [
    ['CMD="flutter test test/a_test.dart"; $CMD', 'CMD="flutter test test/a_test.dart"; node "R" $CMD'],
    ['F=flutter; $F test test/a_test.dart', 'F=flutter; node "R" $F test test/a_test.dart'],
    ['F=flutter; "$F" test test/a_test.dart', 'F=flutter; node "R" "$F" test test/a_test.dart'],
  ]) {
    assert.equal(rerouted(cmd, { runner }), want, cmd);
  }
  assert.equal(rerouted('CMD="git status"; $CMD', { runner }), null);
  // Bypassing the scheduler through a heavy variable or light client is still refused.
  const says = (command) => answer({ tool_name: 'Bash', cwd: '/x', tool_input: { command } })?.hookSpecificOutput;
  for (const cmd of [
    'HEAVY="dart tool/heavy.dart --"; FUSHI_HEAVY=off $HEAVY flutter test test/a_test.dart',
    'H=tool/heavy.dart; FUSHI_HEAVY=off dart "$H" -- flutter test test/a_test.dart',
    'FUSHI_HEAVY=off node tool/claude_hooks/heavy_client.mjs heavy -- flutter test',
    'FUSHI_HEAVY=off fushi/.dart_tool/client-heavy-0123456789abcdef01234567 -- flutter test',
  ]) {
    const out = says(cmd);
    assert.equal(out?.permissionDecision, 'deny', cmd);
    assert.match(out.permissionDecisionReason, /绕过调度器/, cmd);
  }
});
