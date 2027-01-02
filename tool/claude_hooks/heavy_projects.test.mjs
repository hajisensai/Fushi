import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { installedEntry, prepareEntries, sourceKey } from './heavy_kernel.mjs';
import { dartOf, installation, projectCommand, reviewProjects } from './heavy_projects.mjs';
import { answer, rerouted } from './require_heavy_lease.mjs';

const hook = (codex) => fileURLToPath(new URL(codex ? './require_heavy_lease.mjs' : './command_hook.mjs', import.meta.url));
const runner = fileURLToPath(new URL('./heavy_exec.mjs', import.meta.url));
const payload = (command, cwd = process.cwd()) => ({
  tool_name: 'Bash', hook_event_name: 'PreToolUse', cwd, tool_input: { command },
});

test('a precompiled entry depends on the actual sources, resolved graph and SDK', (t) => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'heavy-compile-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const put = (file, body) => {
    const name = path.join(dir, file);
    mkdirSync(path.dirname(name), { recursive: true });
    writeFileSync(name, body);
    return name;
  };
  const script = put('fushi/tool/heavy_projects.dart', "import 'dart:io';\nimport 'policy.dart';");
  const dart = put('sdk/bin/dart', '');
  put('sdk/version', 'v1');
  put('.dart_tool/package_config.json', '{}');
  put('fushi/tool/policy.dart', "export 'nested.dart';");
  put('fushi/tool/nested.dart', "part 'policy.dart';");
  const before = sourceKey(script, dart);
  for (const [key, value] of [['fushi/tool/nested.dart', 'changed'], ['.dart_tool/package_config.json', 'v2'],
    ['sdk/version', 'new']]) {
    const original = readFileSync(path.join(dir, key));
    put(key, value);
    assert.notEqual(sourceKey(script, dart), before);
    put(key, original);
    assert.equal(sourceKey(script, dart), before);
  }
  assert.throws(() => installedEntry('../bad', dart));
});

test('only an exact portable prefix needs the extra inspection', () => {
  for (const c of ['go test ./...', 'go vet ./...', 'go build', 'dotnet test core.sln',
    'dotnet build', 'ctest', 'ctest -R foo', 'cmake --build out --target test',
    'gradle check', './gradlew :lib:test', '.\\gradlew.bat --no-daemon build',
    'cargo test f', 'cargo clippy', 'dart analyze', 'flutter test', 'node --test',
    'npm run verify', 'npm test', 'py -m unittest', 'python3 -m unittest discover']) {
    assert.ok(projectCommand(c.split(' ')), c);
  }
  for (const c of ['cargo build', 'go get', 'dotnet publish', 'ctest -N', 'gradlew publish',
    'gradlew assembleRelease', 'scripts/gradlew test', 'C:\\bin\\gradle.exe test', 'dart compile', 'npm run verification', 'node script.js --test',
    'python -m pytest', 'python unittest', './cargo test', 'C:\\sdk\\dart.exe test', 'constructor hi']) {
    assert.equal(projectCommand(c.split(' ')), false, c);
  }
  assert.equal(reviewProjects([], {}), null);
  assert.equal(reviewProjects([{ words: ['cargo', 'test'], dir: installation, literal: true }], {}), null);
});

test('a project question pins only the right step, without changing host permission decisions', () => {
  const notice = { code: '012345abcdef', question: '项目「样例」(012345abcdef) 的 cargo test 本次在本机运行。' };
  const inspect = (runs) => {
    assert.deepEqual(runs[0].words, ['cargo', 'test']);
    assert.equal(runs[0].dir, process.cwd());
    return { notices: [notice], local: new Set([0]) };
  };
  for (const codex of [false, true]) {
    const a = answer(payload('cargo test'), { codex, inspect });
    const h = a.hookSpecificOutput;
    assert.equal(a.systemMessage, notice.question);
    assert.ok(h.additionalContext.includes(notice.question));
    assert.match(h.additionalContext, /--projects .*allow.*local.*later/);
    assert.match(h.updatedInput.command, /heavy_exec\.mjs" --project-local cargo test$/);
    assert.equal(rerouted(h.updatedInput.command), null);
    assert.equal(h.permissionDecision, codex ? 'allow' : undefined);
    const compound = answer(payload('cargo test && npm test'), { codex, inspect }).hookSpecificOutput;
    const text = codex ? compound.permissionDecisionReason : compound.updatedInput.command;
    assert.match(text, /--project-local cargo test && node .*heavy_exec\.mjs" npm test$/);
    assert.equal(compound.permissionDecision, codex ? 'deny' : undefined);
    const sub = answer({ ...payload('cargo test'), agent_id: 'child' }, { codex, inspect }).hookSpecificOutput;
    assert.match(sub.additionalContext, /主对话/);
    assert.match(sub.updatedInput.command, /heavy_exec\.mjs" --project-local cargo/);
    for (const p of [payload('node "runner/heavy_exec.mjs" --projects allow 012345abcdef'),
      payload('git status'), { ...payload('cargo test'), hook_event_name: 'PermissionRequest' }]) {
      assert.equal(answer(p, { codex, inspect: () => assert.fail('not an admission') }), null);
    }
  }
});

test('real PreToolUse and project CLI share choices across agents with no uploads', {
  skip: dartOf(installation) === null ? 'requires the bootstrapped scheduler SDK' : false,
}, async (t) => {
  // As installed. From its sources the client compiles on every call, for seconds, and a busy machine then takes longer
  // than the hook waits for an answer: it asked nothing, at another step each time.
  prepareEntries(dartOf(installation));
  const temp = mkdtempSync(path.join(os.tmpdir(), 'heavy-agent-'));
  t.after(() => rmSync(temp, { recursive: true, force: true }));
  const cwd = path.join(temp, 'sample project');
  const state = path.join(temp, 'state');
  const workers = path.join(temp, 'workers.local.json');
  const cloud = path.join(temp, 'codex.local.json');
  // Only what finds and starts the programs. A build tool's own variables keep its run here without a question
  // (HeavyProjectProfile.hereEnv), and a session may have any: a cloud one's proxy sets JAVA_TOOL_OPTIONS.
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) =>
    /^(?:PATH|PATHEXT|HOME|USERPROFILE|SYSTEMROOT|SYSTEMDRIVE|WINDIR|COMSPEC|APPDATA|LOCALAPPDATA|TEMP|TMP|TMPDIR|LANG|LC_ALL)$/i.test(k)));
  env.FUSHI_DIST_CONFIG = workers;
  env.FUSHI_HEAVY_DIR = state;
  const box = (name) => writeFileSync(cloud, JSON.stringify({
    machines: 1, env: 'asenvcfg_test', box: 'https://github.com/owner/' + name + '.git',
  }));
  mkdirSync(cwd);
  writeFileSync(workers, '{"workers":[]}');
  box('private-mail');
  const git = (...args) => execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@localhost', ...args],
    { cwd, env, stdio: 'pipe' });
  git('init', '-q');
  writeFileSync(path.join(cwd, 'package.json'), '{"name":"sample"}');
  git('add', '--', 'package.json');
  git('commit', '-q', '-m', 'fixture');
  // No project-controlled SDK, config or shell code participates.
  mkdirSync(path.join(cwd, '.dart_tool'));
  writeFileSync(path.join(cwd, '.dart_tool', 'package_config.json'), 'bad-json');
  const call = (args, input, status = 0) => {
    const r = spawnSync(process.execPath, args, { cwd, env, input, encoding: 'utf8', timeout: 20000 });
    assert.equal(r.status, status, String(r.error || r.stderr));
    return r.stdout;
  };
  const ask = (codex, command = 'node --test') => JSON.parse(call([hook(codex), ...(codex ? ['--codex'] : [])],
    JSON.stringify(payload(command, cwd))));
  const cli = (...args) => call([runner, '--projects', ...args]);
  assert.equal(ask(true, 'go test ./...').systemMessage, undefined);
  assert.equal(existsSync(state), false);
  const first = ask(true);
  assert.match(first.systemMessage, /sample_project.*node --test.*本机.*未提交.*未忽略.*Codex/);
  assert.doesNotMatch(first.systemMessage, /private-mail|github\.com|heavy-agent-|asenvcfg/);
  assert.match(first.hookSpecificOutput.updatedInput.command, /--project-local node --test/);
  assert.equal(first.hookSpecificOutput.permissionDecision, 'allow');
  const code = first.systemMessage.match(/[a-f0-9]{12}/)[0];
  assert.equal(ask(false).systemMessage, undefined);
  assert.match(cli('list'), /待确认/);
  assert.match(cli('later', code), /7 天/);
  assert.equal(ask(true).systemMessage, undefined);
  assert.match(cli('local', code), /只在本机/);
  assert.match(ask(false).hookSpecificOutput.updatedInput.command, /--project-local/);
  assert.match(cli('reset', code), /待确认/);
  const claude = ask(false);
  assert.equal(claude.systemMessage, first.systemMessage);
  assert.equal(claude.hookSpecificOutput.permissionDecision, undefined);
  assert.match(cli('allow', code), /允许上云/);
  const approved = ask(true);
  assert.equal(approved.systemMessage, undefined);
  assert.doesNotMatch(approved.hookSpecificOutput.updatedInput.command, /--project-local/);
  box('changed-mail');
  assert.match(cli('list'), /暂停上云/);
  call([runner, '--projects', 'allow', code], undefined, 64);
  const changed = ask(false);
  assert.match(changed.systemMessage, /sample_project/);
  assert.ok(!changed.systemMessage.includes(code));
  const dir = path.join(state, 'project-choices');
  const rows = readdirSync(dir).filter((file) => file.endsWith('.json'));
  assert.equal(rows.length, 1);
  const record = readFileSync(path.join(dir, rows[0]), 'utf8');
  assert.doesNotMatch(record, /github\.com|asenvcfg|heavy-agent-|changed-mail/);
  assert.deepEqual(readdirSync(state), ['project-choices']);
  box('another-mail');
  const invoke = (codex) => new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [hook(codex), ...(codex ? ['--codex'] : [])], {
      cwd, env, timeout: 20000, windowsHide: true,
    });
    const chunks = [];
    child.stdout.on('data', (chunk) => chunks.push(chunk));
    child.stderr.resume();
    child.on('error', reject);
    child.on('close', (status) => {
      if (status !== 0) return reject(new Error('hook status ' + status));
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); }
      catch (e) { reject(e); }
    });
    child.stdin.end(JSON.stringify(payload('node --test', cwd)));
  });
  // The first due reminder is claimed under one interprocess lock.
  const concurrent = await Promise.all([invoke(false), invoke(true)]);
  assert.equal(concurrent.filter((r) => r.systemMessage).length, 1);
  assert.ok(concurrent.every((r) => r.hookSpecificOutput.updatedInput.command.includes('--project-local')));
  // Project selection is shared across languages. Only an operation
  // without expected local products may reach the upload path.
  const id = concurrent.find((r) => r.systemMessage).systemMessage.match(/[a-f0-9]{12}/)[0];
  const put = (file, text) => writeFileSync(path.join(cwd, file), text);
  put('go.mod', 'module example.invalid/sample\n');
  put('Demo.csproj', '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup></Project>');
  put('build.gradle', 'plugins { id "java" }\n');
  put('CMakeLists.txt', 'project(example)\n');
  mkdirSync(path.join(cwd, 'build'));
  const gradle = path.join(cwd, 'gradle', 'wrapper');
  mkdirSync(gradle, { recursive: true });
  put('gradlew.bat', 'echo never-run\n');
  put('gradlew', '#!/bin/sh\nexit 78\n');
  put('gradle/wrapper/gradle-wrapper.jar', 'not executed');
  put('gradle/wrapper/gradle-wrapper.properties', 'distributionUrl=https\\://services.gradle.org/distributions/gradle-8.14.2-bin.zip\n');
  for (const [cmd, task] of [
    ['go test ./...', 'go test'], ['dotnet test Demo.csproj', 'dotnet test'],
    ['.\\gradlew.bat :app:test', 'gradlew test'], ['ctest --test-dir build -R fast', 'ctest'],
    ['cmake --build build --target test', 'ctest'], ['go build ./...', 'go build'],
  ]) {
    cli('reset', id);
    const p = ask(true, cmd);
    assert.ok(p.systemMessage?.includes(task), cmd + ' ' + JSON.stringify(p));
    assert.ok(p.systemMessage.includes(id));
    assert.ok(p.hookSpecificOutput.updatedInput.command.endsWith('--project-local ' + cmd));
    assert.match(p.hookSpecificOutput.additionalContext, /--check-only/);
    assert.equal(ask(false, cmd).systemMessage, undefined);
  }
  cli('allow', id);
  for (const cmd of ['go vet ./...', 'dotnet test', './gradlew test', 'gradle check', 'ctest']) {
    const out = ask(false, cmd);
    assert.doesNotMatch(out.hookSpecificOutput.updatedInput.command, /--project-local/, cmd);
  }
  for (const cmd of ['go build ./...', 'dotnet build', './gradlew build', 'cmake --build build']) {
    assert.match(ask(true, cmd).hookSpecificOutput.updatedInput.command, /--project-local/, cmd);
  }
  assert.deepEqual(readdirSync(state), ['project-choices']);
});
