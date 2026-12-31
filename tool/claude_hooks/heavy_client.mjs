// What waits for the scheduler has to weigh next to nothing: there is one of it for every command that queues.
//
// `dart tool/heavy.dart` compiles itself in its own process, and the compiler stays in it: 300-410 MB for as long as it
// waits. 2026-12-31 two dozen of them held 6 GB of a 14 GB machine, and the kernel killed the compiler of the one test
// that ran. A kernel file still takes 95 MB; the same program compiled to machine code 19.
//
//   node heavy_client.mjs <heavy|dist_test> [arguments...]
//
// runs fushi/tool/<name>.dart of the checkout this file is in, that way. The program is built once for its sources,
// its SDK and its packages, in a store every checkout of the machine shares, and lies as a copy in the checkout's own
// fushi/.dart_tool (it finds the checkout by where it is; and what writes there reaches no other checkout). Both are
// held against the digest taken when it was built before they are used, as installedEntry does (heavy_kernel.mjs).
// Whatever keeps it from being built, the source runs.
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  chmodSync, copyFileSync, existsSync, linkSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, statSync,
  utimesSync, writeFileSync,
} from 'node:fs';
import { homedir } from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

import { dartOf } from './heavy_projects.mjs';

const CLIENTS = new Set(['heavy', 'dist_test']);
const EXE = process.platform === 'win32' ? '.exe' : '';
const KEPT = 7 * 86400000;
const BUILD_LIMIT = 180000;

const store = (env) => path.join(env.FUSHI_HEAVY_CLIENTS
  || path.join(env.XDG_CACHE_HOME || path.join(homedir(), '.cache'), 'fushi', 'heavy-clients'));

const digest = (file) => createHash('sha256').update(readFileSync(file)).digest('hex');

/** What goes into the program: every file [script] reaches, in other packages too, by its content, and the SDK. No
 * version or directory stands for a package: a patched or a local one keeps both while it changes. The same in every
 * checkout with the same files. */
export function clientKey(checkout, script, dart) {
  const hash = createHash('sha256').update('v2\n');
  const dir = path.join(checkout, '.dart_tool');
  const packages = new Map(JSON.parse(readFileSync(path.join(dir, 'package_config.json'), 'utf8')).packages.map((p) => {
    const root = new URL(p.rootUri.replace(/\/?$/, '/'), pathToFileURL(dir + path.sep));
    return [p.name, { lib: fileURLToPath(new URL(p.packageUri ?? 'lib/', root)), language: p.languageVersion }];
  }));
  hash.update(`dart ${dart}\n`).update(readFileSync(path.join(path.dirname(dart), '../version')));
  // [file, what it is called here, its package].
  const work = [[script, path.basename(script), null]];
  const seen = new Set();
  while (work.length) {
    const [file, name, of] = work.pop();
    if (seen.has(file)) continue;
    seen.add(file);
    const bytes = readFileSync(file);
    hash.update(`${name} ${bytes.length} ${of === null ? '' : packages.get(of).language}\n`).update(bytes);
    // With the other files of a conditional import: which one is compiled is the compiler's business.
    for (const [, uris] of bytes.toString('utf8').matchAll(/^\s*(?:import|export|part)\s+(['"][^;]+);/gm)) {
      for (const [, uri] of uris.matchAll(/['"]([^'"]+)['"]/g)) {
        const inside = /^package:([^/]+)\/(.+)$/.exec(uri);
        if (inside) {
          const p = packages.get(inside[1]);
          if (p) work.push([path.join(p.lib, inside[2]), uri, inside[1]]);
        } else if (/[.]dart$/.test(uri) && !uri.includes(':')) {
          const there = path.resolve(path.dirname(file), uri);
          if (existsSync(there)) work.push([there, path.posix.join(path.posix.dirname(name), uri), of]);
        }
      }
    }
  }
  return hash.digest('hex').slice(0, 24);
}

const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const alive = (pid) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === 'EPERM';
  }
};

/** Whether [file] is there and is what was built; [sum]: where that says so. */
function intact(file, sum) {
  try {
    return digest(file) === readFileSync(sum, 'utf8');
  } catch {
    return false;
  }
}

/** Builds [to], once however many ask for it. [current]: whether the sources are still those [to] is named by. */
function build(script, dart, to, cwd, say, current) {
  mkdirSync(path.dirname(to), { recursive: true, mode: 0o700 });
  const sum = to + '.sha256';
  const lock = to + '.building';
  const until = Date.now() + BUILD_LIMIT;
  for (;;) {
    if (intact(to, sum)) return true;
    try {
      writeFileSync(lock, String(process.pid), { flag: 'wx' });
      break;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
    }
    let owner = 0;
    let since = Date.now();
    try {
      owner = Number(readFileSync(lock, 'utf8'));
      since = statSync(lock).mtimeMs;
    } catch { continue; /* done this moment */ }
    if (owner ? !alive(owner) : Date.now() - since > 5000) rmSync(lock, { force: true });
    else if (Date.now() > until) return false;
    else sleep(200);
  }
  const temp = `${to}.${process.pid}.tmp${EXE}`;
  try {
    if (intact(to, sum)) return true;
    say(`heavy_client: building ${path.basename(script)} (once for these sources)`);
    const r = spawnSync(dart, ['compile', 'exe', `-DFUSHI_LIGHT_CLIENT_DART=${dart}`, '-o', temp, script], {
      cwd, encoding: 'utf8', shell: false, windowsHide: true, timeout: BUILD_LIMIT,
    });
    if (r.status !== 0) {
      say(`heavy_client: not built: ${`${r.stdout ?? ''}${r.stderr ?? ''}${r.error ?? ''}`.trim().split('\n').slice(-3).join(' | ')}`);
      return false;
    }
    if (!current()) {
      say('heavy_client: the sources changed while it was built');
      return false;
    }
    chmodSync(temp, 0o555);
    // Without its digest it is none: a build cut short here is done again.
    rmSync(sum, { force: true });
    writeFileSync(temp + '.sum', digest(temp));
    renameSync(temp, to);
    renameSync(temp + '.sum', sum);
    return true;
  } finally {
    rmSync(temp, { force: true });
    rmSync(temp + '.sum', { force: true });
    rmSync(lock, { force: true });
  }
}

/** Puts [temp] at [to], unless what is there is good: another command of this checkout may have put it there this
 * moment and run it, and a program whose file was replaced cannot start itself again. */
export function place(temp, to, sum) {
  try {
    linkSync(temp, to);
    return;
  } catch (e) {
    if (e.code === 'EEXIST' && intact(to, sum)) return;
  }
  renameSync(temp, to);
}

/** Deletes in [dir] what [mine] matches and nobody used for a week, but [keep]. What runs stays (Windows). */
function sweep(dir, mine, keep) {
  for (const name of readdirSync(dir)) {
    if (!mine.test(name) || name.startsWith(keep)) continue;
    const file = path.join(dir, name);
    try {
      if (Date.now() - statSync(file).mtimeMs > KEPT) rmSync(file, { force: true });
    } catch { /* somebody else did, or it runs */ }
  }
}

/** The program fushi/tool/[name].dart of [checkout] is, built if need be; null: run the source. */
export function clientOf(name, checkout, dart, env = process.env, say = (l) => process.stderr.write(l + '\n')) {
  if (!CLIENTS.has(name)) throw new Error('unknown client');
  const tool = path.join(checkout, 'fushi', 'tool');
  // One from before this takes itself for the SDK's dart.
  if (!existsSync(path.join(tool, 'test_flow', 'light_client.dart'))) return null;
  try {
    const script = path.join(tool, name + '.dart');
    const key = clientKey(checkout, script, dart);
    const dir = path.join(checkout, 'fushi', '.dart_tool');
    const here = path.join(dir, `client-${name}-${key}${EXE}`);
    const built = path.join(store(env), `${name}-${key}${EXE}`);
    const now = new Date();
    if (!intact(here, built + '.sha256')) {
      const current = () => clientKey(checkout, script, dart) === key;
      if (!build(script, dart, built, path.join(checkout, 'fushi'), say, current)) return null;
      sweep(path.dirname(built), new RegExp(`^${name}-[0-9a-f]{24}`), path.basename(built));
      mkdirSync(dir, { recursive: true });
      const temp = `${here}.${process.pid}.tmp`;
      try {
        copyFileSync(built, temp);
        chmodSync(temp, 0o555);
        place(temp, here, built + '.sha256');
      } finally {
        rmSync(temp, { force: true });
      }
      if (!intact(here, built + '.sha256')) return null;
      sweep(dir, new RegExp(`^client-${name}-[0-9a-f]{24}`), path.basename(here));
    }
    for (const used of [here, built, built + '.sha256']) if (existsSync(used)) utimesSync(used, now, now);
    return here;
  } catch (e) {
    say(`heavy_client: ${e.message}`);
    return null;
  }
}

/** The command that runs fushi/tool/[name].dart of [checkout] with [args]. */
export function clientCommand(name, checkout, dart, args, env = process.env) {
  const exe = clientOf(name, checkout, dart, env);
  return exe !== null
    ? [exe, ...args]
    // It would only come back here.
    : [dart, '-DFUSHI_CLIENT_FROM_SOURCE=true', path.join(checkout, 'fushi', 'tool', name + '.dart'), ...args];
}

/** Becomes [exe], where the system can: nothing of this process waits with it. Returns where it cannot. */
export function become(exe, args) {
  if (process.platform === 'win32' || typeof process.execve !== 'function') return;
  // Not a script without `#!`, nor a name to be looked up.
  if (!path.isAbsolute(exe)) return;
  try {
    process.removeAllListeners('warning');
    process.on('warning', () => {});
    process.execve(exe, [exe, ...args], { ...process.env });
  } catch { /* the caller starts it as a child */ }
}

/** Runs [exe] in this process's place, with its streams and its exit code. */
export function runAs(exe, args) {
  become(exe, args);
  const child = spawn(exe, args, { stdio: 'inherit' });
  // The console / process group gives the child the same signal; this one only has to outlive it.
  for (const signal of ['SIGINT', 'SIGBREAK', 'SIGHUP']) process.on(signal, () => {});
  process.on('SIGTERM', () => child.kill('SIGTERM'));
  child.on('error', (e) => {
    console.error(`heavy_client: ${exe}: ${e.message}`);
    process.exit(127);
  });
  child.on('exit', (code, signal) => process.exit(signal === null ? code : 128 + 15));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [name, ...args] = process.argv.slice(2);
  const checkout = fileURLToPath(new URL('../../', import.meta.url)).replace(/[\\/]$/, '');
  const dart = dartOf(checkout);
  if (!CLIENTS.has(name) || dart === null) {
    console.error(dart === null ? `heavy_client: ${checkout} has not been through pub get` : 'usage: node heavy_client.mjs <heavy|dist_test> [arguments...]');
    process.exit(dart === null ? 125 : 64);
  }
  const [exe, ...rest] = clientCommand(name, checkout, dart, args);
  runAs(exe, rest);
}
