#!/usr/bin/env node
// `node heavy_exec.mjs [--wait-max-min=N] <command...>`: runs the command through the scheduler of the checkout it is
// started in (fushi/tool/heavy.dart), with this process's directory, environment and streams, and exits with its
// code. Put in front of a bare heavy command by require_heavy_lease.mjs.
//
// Other projects use the installation's scheduler. Only a registered
// guest or an expressly approved project may get a snapshot. Other work runs locally with
// its original cwd, executable and arguments. CI, workers, nested calls,
// an explicit opt-out and an unbootstrapped scheduler run directly.

import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { applySessionEnvironment } from '../cloud_session/environment.mjs';
import { guestTarget } from './heavy_guest.mjs';
import { installedEntry } from './heavy_kernel.mjs';
import { dartOf, installation, projectCli, projectCommand } from './heavy_projects.mjs';

export { dartOf };
import { externalCargo, externalCTest, heavyEntry, workspaceRun, workspaceScript } from './require_heavy_lease.mjs';
import { exeName } from './shell_segments.mjs';

/** The checkout [from] is in: the nearest directory above it with fushi/tool/heavy.dart; null outside one. */
export function checkoutOf(from) {
  for (let dir = path.resolve(from); ; dir = path.dirname(dir)) {
    if (existsSync(path.join(dir, 'fushi', 'tool', 'heavy.dart'))) return dir;
    if (existsSync(path.join(dir, '.git')) || path.dirname(dir) === dir) return null;
  }
}

/** Why [command] runs right here, or null: it goes through [checkout]'s scheduler. */
export function directReason(command, checkout, env) {
  if (env.CI === 'true') return 'CI';
  if (env.FUSHI_HEAVY === 'off') return 'FUSHI_HEAVY=off';
  if (env.FUSHI_HEAVY_LEASE) return 'inside a scheduled run';
  if (env.DIST_CHECKOUT) return 'a dist worker';
  if (checkout === null) return 'no checkout';
  const app = ['flutter', 'dart', 'gradlew', 'gradle', 'xcodebuild'].includes(exeName(command[0]));
  if (!app && !existsSync(path.join(checkout, 'fushi', 'tool', 'test_flow', 'heavy_commands.dart'))) {
    return 'its scheduler does not know native builds';
  }
  return null;
}

/** Only Fushi and known guest operations can enter their specialized
 * paths. A workspace command cannot opt a directory into a snapshot. */
export function routeFor(command, cwd, own = checkoutOf(path.dirname(fileURLToPath(import.meta.url)))) {
  const hasGuest = own !== null && existsSync(path.join(own, 'fushi', 'tool', 'test_flow', 'heavy_guest.dart'));
  if (guestTarget(command, cwd) !== null) return { checkout: hasGuest ? own : null, workspace: false };
  const local = checkoutOf(cwd);
  const fvm = exeName(command[0]) === 'fvm';
  const entry = heavyEntry(fvm ? command.slice(1) : command);
  if (workspaceRun(command) || workspaceScript(command, cwd) || externalCargo(command, cwd) || externalCTest(command, cwd) || (entry && !entry.path && (!local || fvm))) {
    return { checkout: hasGuest ? own : null, workspace: true };
  }
  return { checkout: entry ? local : null, workspace: false };
}

export function schedulerOf(command, cwd, own) {
  return routeFor(command, cwd, own).checkout;
}

/** On Windows a command word without its extension is the .bat / .cmd / .exe next to it or on PATH. */
function resolved(exe, env) {
  if (process.platform !== 'win32' || path.extname(exe) !== '') return exe;
  const dirs = /[\\/]/.test(exe) ? [''] : (env.PATH ?? env.Path ?? '').split(path.delimiter);
  for (const dir of dirs) {
    for (const ext of ['.exe', '.bat', '.cmd']) {
      const file = dir === '' ? exe + ext : path.join(dir, exe + ext);
      if (existsSync(file)) return file;
    }
  }
  return exe;
}

function run(exe, args) {
  let child;
  if (/\.(bat|cmd)$/i.test(exe)) {
    // Only cmd.exe runs these. Quoted as it reads them: every word, a quote doubled.
    const quoted = [exe, ...args].map((a) => (/^[\w./:\\=+,-]+$/.test(a) ? a : `"${a.replaceAll('"', '""')}"`));
    child = spawn(process.env.ComSpec ?? 'cmd.exe', ['/d', '/s', '/c', `"${quoted.join(' ')}"`], {
      stdio: 'inherit',
      windowsVerbatimArguments: true,
    });
  } else {
    child = spawn(exe, args, { stdio: 'inherit' });
  }
  // The console / process group gives the child the same signal; this one only has to outlive it.
  for (const signal of ['SIGINT', 'SIGBREAK', 'SIGHUP']) process.on(signal, () => {});
  process.on('SIGTERM', () => child.kill('SIGTERM'));
  child.on('error', (e) => {
    console.error(`heavy_exec: ${exe}: ${e.message}`);
    process.exit(127);
  });
  child.on('exit', (code, signal) => process.exit(signal === null ? code : 128 + 15));
}

function main(argv) {
  applySessionEnvironment(fileURLToPath(import.meta.url));
  if (argv[0] === '--projects') {
    const dart = dartOf(installation);
    if (!dart || !existsSync(projectCli)) {
      console.error('heavy_exec: the installed scheduler is not ready for project choices');
      process.exit(69);
    }
    return run(dart, [installedEntry('heavy_projects', dart), ...argv.slice(1)]);
  }
  const own = [];
  let local = false;
  while (argv[0]?.startsWith('--')) {
    const option = argv.shift();
    if (option === '--project-local') local = true;
    else if (option !== '--review-project') own.push(option);
  }
  if (argv.length === 0) {
    console.error('usage: node heavy_exec.mjs [--wait-max-min=N] <command...>');
    process.exit(64);
  }
  // A checkout may have changed since the question. Its first task
  // must stay local even if a newly present marker matches a known guest.
  const { checkout, workspace } = local
    ? { checkout: installation, workspace: true }
    : routeFor(argv, process.cwd());
  if (process.platform === 'win32' && /\.ps1$/i.test(argv[0])) {
    // A PowerShell script is not a Win32 executable. Do not override execution policy.
    const shell = resolved('pwsh', process.env) === 'pwsh' ? 'powershell' : 'pwsh';
    argv = [shell, '-File', ...argv];
  }
  const command = [resolved(argv[0], process.env), ...argv.slice(1)];
  if (own.includes('--session-env')) return run(command[0], command.slice(1));
  if (workspace) {
    own.push('--workspace');
    if (!local && projectCommand(argv)) own.push('--review-project');
  }
  if (directReason(command, checkout, process.env) === null) {
    const dart = dartOf(checkout);
    if (dart !== null) {
      // A bare name stays one: heavy.dart picks the checkout's own SDK for `flutter` / `dart`.
      const first = /[\\/]/.test(argv[0]) ? command[0] : argv[0];
      const entry = workspace && path.resolve(checkout) === path.resolve(installation)
        ? installedEntry('heavy', dart)
        : path.join(checkout, 'fushi', 'tool', 'heavy.dart');
      return run(dart, [entry, ...own, '--', first, ...argv.slice(1)]);
    }
    console.error(`heavy_exec: ${checkout} has not been through pub get; running here without the scheduler`);
  }
  return run(command[0], command.slice(1));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2));
}
