#!/usr/bin/env node
// `node heavy_exec.mjs [--wait-max-min=N] <command...>`: runs the command through the scheduler of the checkout it is
// started in (fushi/tool/heavy.dart), with this process's directory, environment and streams, and exits with its
// code. Put in front of a bare heavy command by require_heavy_lease.mjs.
//
// Runs the command itself, as it was typed, where the scheduler does not apply: CI, FUSHI_HEAVY=off, inside a
// scheduled run (FUSHI_HEAVY_LEASE), on a dist worker, outside a checkout that has the scheduler -- unless it is about
// a checkout of another registered repository (heavy_guest.mjs): that goes to the scheduler of the checkout this file is
// in, still with the directory it was typed in -- in one that has not
// been through pub get, and a native build in a checkout from before the scheduler knew them (it would be booked, and
// wait, as an app build).

import { spawn } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { guestOperand, guestTarget } from './heavy_guest.mjs';
import { heavyEntry } from './require_heavy_lease.mjs';
import { exeName } from './shell_segments.mjs';

/** The checkout [from] is in: the nearest directory above it with fushi/tool/heavy.dart; null outside one. */
export function checkoutOf(from) {
  for (let dir = path.resolve(from); ; dir = path.dirname(dir)) {
    if (existsSync(path.join(dir, 'fushi', 'tool', 'heavy.dart'))) return dir;
    if (path.dirname(dir) === dir) return null;
  }
}

/** The `dart` of the SDK the checkout was resolved with, or null. */
export function dartOf(checkout) {
  const config = path.join(checkout, '.dart_tool', 'package_config.json');
  if (!existsSync(config)) return null;
  const root = JSON.parse(readFileSync(config, 'utf8')).flutterRoot;
  if (typeof root !== 'string') return null;
  const dart = path.join(
    fileURLToPath(root), 'bin', 'cache', 'dart-sdk', 'bin', process.platform === 'win32' ? 'dart.exe' : 'dart');
  return existsSync(dart) ? dart : null;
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

/** The checkout whose scheduler runs [command] typed in [cwd]; null: none does. [own]: the one this file is in. */
export function schedulerOf(command, cwd, own = checkoutOf(path.dirname(fileURLToPath(import.meta.url)))) {
  if (guestTarget(command, cwd) !== null) {
    const knows = own !== null && existsSync(path.join(own, 'fushi', 'tool', 'test_flow', 'heavy_guest.dart'));
    return knows ? own : null;
  }
  // Heavy only there, and it turned out not to be there.
  if (heavyEntry(command) === null && guestOperand(command) !== null) return null;
  return checkoutOf(cwd);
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
  const own = [];
  while (argv[0]?.startsWith('--')) own.push(argv.shift());
  if (argv.length === 0) {
    console.error('usage: node heavy_exec.mjs [--wait-max-min=N] <command...>');
    process.exit(64);
  }
  const command = [resolved(argv[0], process.env), ...argv.slice(1)];
  const checkout = schedulerOf(argv, process.cwd());
  if (directReason(command, checkout, process.env) === null) {
    const dart = dartOf(checkout);
    if (dart !== null) {
      // A bare name stays one: heavy.dart picks the checkout's own SDK for `flutter` / `dart`.
      const first = /[\\/]/.test(argv[0]) ? command[0] : argv[0];
      return run(dart, [path.join(checkout, 'fushi', 'tool', 'heavy.dart'), ...own, '--', first, ...argv.slice(1)]);
    }
    console.error(`heavy_exec: ${checkout} has not been through pub get; running here without the scheduler`);
  }
  return run(command[0], command.slice(1));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2));
}
