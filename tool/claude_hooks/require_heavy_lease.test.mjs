import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { test } from 'node:test';

import { checkoutOf, dartOf, directReason, schedulerOf } from './heavy_exec.mjs';
import { LIST } from './heavy_guest.mjs';
import { answer, findBareHeavyCommand, rerouted, splitSegments } from './require_heavy_lease.mjs';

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
    // Steps of an edit loop: seconds of work, nothing to gain from a detour.
    'cargo build',
    'cargo build --profile quick -p fushi_fsrs',
    'cargo check',
    'cargo test --profile quick --lib sync2::tests',
    'cargo test -p fushi_fsrs --features id_audit causal 2>&1 | tail -5',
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
    'FUSHI_HEAVY=off flutter test test/a_test.dart',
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
  assert.equal(rerouted('cargo test', { runner, waitMaxMin: 10 }), `${n} --wait-max-min=10 cargo test`);
});

test('the answer replaces only the command; a clash with another rewriting hook is refused with the command', () => {
  const input = { command: 'flutter test a_test.dart', timeout: 1000, description: 'd' };
  const main = answer({ tool_name: 'Bash', cwd: 'D:/x', tool_input: input }).hookSpecificOutput;
  assert.equal(main.permissionDecision, undefined);
  assert.equal(main.updatedInput.timeout, 1000);
  assert.equal(main.updatedInput.description, 'd');
  assert.match(main.updatedInput.command, /^node ".*\/heavy_exec\.mjs" flutter test a_test\.dart$/);
  const agent = { tool_name: 'Bash', cwd: 'D:/x', agent_id: 'a1', tool_input: input };
  assert.match(answer(agent).hookSpecificOutput.updatedInput.command, /heavy_exec\.mjs" --wait-max-min=10 flutter/);
  for (const clash of [
    { ...agent, tool_input: { ...input, timeout: 600000 } },
    { ...agent, tool_input: { command: 'dart tool/heavy.dart -- true; flutter test a_test.dart' } },
    { tool_name: 'Bash', cwd: 'D:\\x', tool_input: { command: 'cd /d/x && flutter test a_test.dart' } },
    { tool_name: 'Bash', cwd: 'D:/x', tool_input: { command: 'S=/tmp/a; flutter test a_test.dart > $S/log' } },
  ]) {
    const out = answer(clash).hookSpecificOutput;
    assert.equal(out.permissionDecision, 'deny');
    assert.match(out.permissionDecisionReason, /heavy_exec\.mjs".* flutter test a_test\.dart/);
  }
  assert.notEqual(answer({ tool_name: 'Bash', cwd: 'D:/x', tool_input: { command: 'cd fushi && flutter test' } })
    .hookSpecificOutput.updatedInput, undefined);
  assert.equal(answer({ tool_name: 'Read', tool_input: { command: 'flutter test' } }), null);
});

test('the hook writes its answer for a payload on stdin, nothing otherwise', () => {
  const hook = fileURLToPath(new URL('./require_heavy_lease.mjs', import.meta.url));
  const run = (command) =>
    spawnSync(process.execPath, [hook], {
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

test('all of cargo that compiles, and the gate scripts, are caught in a registered repository and only there', (t) => {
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
    assert.ok(!heavy(cmd, other), `unregistered: ${cmd}`);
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
  assert.ok(!heavy(`cargo check --manifest-path ${other}/Cargo.toml`, main));
  assert.ok(!heavy(`cd ${other} && cargo check`, main));
  if (process.platform === 'win32') {
    const msys = wt.replace(/^([A-Za-z]):/, (_, d) => `/${d.toLowerCase()}`);
    assert.ok(heavy(`cd ${msys} && cargo check`, other), 'as Git Bash writes a path');
  }
  const out = answer({ tool_name: 'Bash', cwd: wt, tool_input: { command: 'cargo check' } });
  assert.match(out.hookSpecificOutput.updatedInput.command, /^node ".*heavy_exec\.mjs" cargo check$/);
});

test('a registered repository goes to the scheduler of the checkout the hook is in; any other is as before', (t) => {
  const { main, wt, other } = guestDirs(t);
  const own = checkoutOf(path.dirname(fileURLToPath(import.meta.url)));
  assert.ok(own !== null);
  assert.equal(schedulerOf(['cargo', 'test', 'probe'], wt), own);
  assert.equal(schedulerOf(['cargo', 'check', '--manifest-path', `${main}/Cargo.toml`], own), own);
  assert.equal(schedulerOf(['node', 'tools/local_gate.mjs'], main), own);
  assert.equal(schedulerOf(['cargo', 'test'], other), null);
  assert.equal(schedulerOf(['cargo', 'test'], own), own);
  // Rewritten only in case it was about a registered one: an edit loop here stays one.
  assert.equal(schedulerOf(['cargo', 'check'], own), null);
  // The hook of a checkout from before this: no scheduler that could.
  assert.equal(schedulerOf(['cargo', 'test'], wt, other), null);
  assert.equal(directReason(['cargo', 'test'], own, { FUSHI_HEAVY_LEASE: '1' }), 'inside a scheduled run');
});
