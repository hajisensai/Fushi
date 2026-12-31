// What waits for the scheduler has to weigh next to nothing: there is one of it for every command that queues.
//
// `dart tool/heavy.dart` compiles itself in its own process, and the compiler stays in it: 300-410 MB for as long as it
// waits. 2026-12-31 two dozen of them held 6 GB of a 14 GB machine, and the kernel killed the compiler of the one test
// that ran. A kernel file still takes 95 MB; the same program compiled to machine code 19.
//
//   node heavy_client.mjs <heavy|dist_test> [arguments...]
//
// runs fushi/tool/<name>.dart of the checkout this file is in, that way. The program is built once for its sources,
// its SDK and its packages, in a store every checkout of the machine shares, and lies as a link in the checkout's own
// fushi/.dart_tool (it finds the checkout by where it is). Whatever keeps it from being built, the source runs.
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

/** What goes into the program: every file [script] reaches, also in the checkout's own packages, the versions of the
 * others, and the SDK. The same in every checkout with the same files. */
export function clientKey(checkout, script, dart) {
  const hash = createHash('sha256');
  const config = JSON.parse(readFileSync(path.join(checkout, '.dart_tool', 'package_config.json'), 'utf8'));
  const own = new Map();
  for (const p of config.packages) {
    const root = fileURLToPath(new URL(p.rootUri.replace(/\/?$/, '/'), pathToFileURL(path.join(checkout, '.dart_tool') + path.sep)));
    const rel = path.relative(checkout, root);
    if (!rel.startsWith('..') && !path.isAbsolute(rel)) own.set(p.name, path.join(root, p.packageUri ?? 'lib/'));
    // Of a hosted or git one its directory names the version.
    else hash.update(`package ${p.name} ${path.basename(root)}\n`);
  }
  hash.update(`dart ${dart}\n`).update(readFileSync(path.join(path.dirname(dart), '../version')));
  const work = [script];
  const seen = new Set();
  while (work.length) {
    const file = work.pop();
    if (seen.has(file)) continue;
    seen.add(file);
    const bytes = readFileSync(file);
    const rel = path.relative(checkout, file).replaceAll('\\', '/');
    hash.update(`${rel} ${bytes.length}\n`).update(bytes);
    for (const [, uri] of bytes.toString('utf8').matchAll(/^\s*(?:import|export|part)\s+['"]([^'"]+)['"]/gm)) {
      const inside = /^package:([^/]+)\/(.+)$/.exec(uri);
      if (inside) {
        if (own.has(inside[1])) work.push(path.join(own.get(inside[1]), inside[2]));
      } else if (!uri.includes(':')) work.push(path.resolve(path.dirname(file), uri));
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

/** Builds [to] once however many ask for it. */
function build(script, dart, to, cwd, say) {
  mkdirSync(path.dirname(to), { recursive: true });
  const lock = to + '.building';
  const until = Date.now() + BUILD_LIMIT;
  for (;;) {
    if (existsSync(to)) return true;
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
    if (existsSync(to)) return true;
    say(`heavy_client: building ${path.basename(script)} (once for these sources)`);
    const r = spawnSync(dart, ['compile', 'exe', `-DFUSHI_LIGHT_CLIENT_DART=${dart}`, '-o', temp, script], {
      cwd, encoding: 'utf8', shell: false, windowsHide: true, timeout: BUILD_LIMIT,
    });
    if (r.status !== 0) {
      say(`heavy_client: not built: ${`${r.stdout ?? ''}${r.stderr ?? ''}${r.error ?? ''}`.trim().split('\n').slice(-3).join(' | ')}`);
      return false;
    }
    chmodSync(temp, 0o755);
    renameSync(temp, to);
    return true;
  } finally {
    rmSync(temp, { force: true });
    rmSync(lock, { force: true });
  }
}

/** Deletes in [dir] what [mine] matches and nobody used for a week, but [keep]. What runs stays (Windows). */
function sweep(dir, mine, keep) {
  for (const name of readdirSync(dir)) {
    if (!mine.test(name) || name === keep) continue;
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
    const now = new Date();
    if (!existsSync(here)) {
      const built = path.join(store(env), `${name}-${key}${EXE}`);
      if (!build(script, dart, built, path.join(checkout, 'fushi'), say)) return null;
      utimesSync(built, now, now);
      sweep(path.dirname(built), new RegExp(`^${name}-[0-9a-f]{24}`), path.basename(built));
      mkdirSync(dir, { recursive: true });
      try {
        linkSync(built, here);
      } catch (e) {
        if (e.code !== 'EEXIST') {
          const temp = `${here}.${process.pid}.tmp`;
          copyFileSync(built, temp);
          renameSync(temp, here);
        }
      }
      sweep(dir, new RegExp(`^client-${name}-[0-9a-f]{24}`), path.basename(here));
    } else utimesSync(here, now, now);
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
