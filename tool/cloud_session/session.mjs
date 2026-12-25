#!/usr/bin/env node
// Makes a Claude cloud session that writes code use the scheduler
// (docs/agent/cloud-units.md): heavy commands go through heavy.dart, and when
// there is more than this machine gets done soon, it asks for further cloud
// machines by itself.
//
//   node session.mjs --install         setup.sh: the hooks and permissions of
//                                      this machine's user
//   node session.mjs --configure       start.sh, at each session start: writes
//                                      the scheduler's config from the
//                                      environment, prints KEY=VALUE lines
//
// The hooks go into the user's settings of the cloud machine, not into the
// repository's: a session with a second repository (the mailbox) does not read
// the repository's hooks. Node built-ins only.

import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// Everything the hooks run is in the checkout this file is in: the environment's own, never the one worked on.
const HERE = path.dirname(fileURLToPath(import.meta.url));

/** What the session need not ask about: the machine is thrown away afterwards, and holds no secret of the owner's. */
export const ALLOWED = ['Bash', 'Edit', 'Write', 'NotebookEdit', 'WebFetch', 'WebSearch'];

/** A desk is replaced after this many days; sched_cloud_box.dart kCloudDeskKept deletes its branches after 7. */
const DESK_DAYS = 4;

/** [settings] with this machine's hooks and permissions, once however often it is called. */
export function withSession(settings, here = HERE) {
  const out = structuredClone(settings);
  out.permissions ??= {};
  out.permissions.allow = [...new Set([...(out.permissions.allow ?? []), ...ALLOWED])];
  out.hooks ??= {};
  const add = (event, file, entry) => {
    const entries = (out.hooks[event] ??= []);
    if (!entries.some((e) => (e.hooks ?? []).some((h) => String(h.command).includes(file)))) entries.push(entry);
  };
  const slashes = (p) => p.replaceAll('\\', '/');
  const start = slashes(path.join(here, 'start.sh'));
  const heavy = slashes(path.join(here, '..', 'claude_hooks', 'require_heavy_lease.mjs'));
  add('SessionStart', 'cloud_session/start.sh', {
    hooks: [{ type: 'command', command: `bash "${start}"`, timeout: 600 }],
  });
  add('PreToolUse', 'require_heavy_lease.mjs', {
    matcher: 'Bash',
    hooks: [{ type: 'command', command: `node "${heavy}"`, timeout: 10 }],
  });
  return out;
}

function install(home) {
  const file = path.join(home, '.claude', 'settings.json');
  const old = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : {};
  const text = `${JSON.stringify(withSession(old), null, 2)}\n`;
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, text);
}

const slug = (url) =>
  url.trim().toLowerCase().replace(/\/+$/, '').replace(/\.git$/, '').split(/[/:]/).slice(-2).join('/');

function originOf(dir) {
  try {
    return execFileSync('git', ['-C', dir, 'remote', 'get-url', 'origin'], { encoding: 'utf8', stdio: 'pipe' }).trim();
  } catch {
    return null;
  }
}

/** The repositories of the session: [from], what is in it and what is beside it. */
export function checkouts(from) {
  const inside = (dir) => {
    try {
      return readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory()).map((e) => path.join(dir, e.name));
    } catch {
      return [];
    }
  };
  const all = [from, ...inside(from), ...inside(path.dirname(from))];
  return [...new Set(all)].filter((d) => existsSync(path.join(d, '.git')));
}

/** The desk to keep, or a new one (sched_cloud_box.dart kCloudDesk). */
export function deskFor(old, now = new Date(), random = randomBytes(4).toString('hex')) {
  const day = (d) => d.toISOString().slice(0, 10).replaceAll('-', '');
  const m = /^d(\d{8})x[0-9a-f]{8}$/.exec(old ?? '');
  if (m !== null && m[1] > day(new Date(now.getTime() - DESK_DAYS * 86400000))) return old;
  return `d${day(now)}x${random}`;
}

/** cloud.local.json from the environment, or why there is none. */
export function cloudConfig(env, { desk, box, tokenFile }) {
  const missing = ['FUSHI_CLOUD_BOX', 'FUSHI_CLOUD_FIRE_URL', 'FUSHI_CLOUD_TOKEN'].filter((k) => !env[k]?.trim());
  if (missing.length > 0) return { why: `the environment has no ${missing.join(', ')}` };
  const machines = Number(env.FUSHI_CLOUD_MACHINES ?? 4);
  if (!Number.isInteger(machines) || machines < 1 || machines > 16) return { why: 'FUSHI_CLOUD_MACHINES must be 1..16' };
  return {
    config: {
      machines,
      box,
      fireUrl: env.FUSHI_CLOUD_FIRE_URL.trim(),
      tokenFile,
      // Shards of other people's pull requests are the owner's machine's to hand out.
      countForCi: false,
      desk,
      sparing: true,
    },
  };
}

function configure(env, home, from) {
  const repos = checkouts(from);
  // A session on another repository (fushi-layout) uses the scheduler of the checkout this file is in, as the hook
  // beside it does (heavy_exec.mjs schedulerOf).
  const checkout =
    repos.find((d) => existsSync(path.join(d, 'fushi', 'tool', 'heavy.dart'))) ?? path.resolve(HERE, '..', '..');
  const dir = path.join(home, '.config', 'fushi-cloud');
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const workers = path.join(dir, 'workers.local.json');
  const cloud = path.join(dir, 'cloud.local.json');
  const tokenFile = path.join(dir, 'token');
  let old;
  try {
    old = JSON.parse(readFileSync(cloud, 'utf8')).desk;
  } catch {
    // The first start.
  }
  // The attached checkout knows how git gets there.
  const wanted = env.FUSHI_CLOUD_BOX?.trim() ?? '';
  const attached = repos.map(originOf).find((o) => o !== null && wanted !== '' && slug(o) === slug(wanted));
  const { config, why } = cloudConfig(env, { desk: deskFor(old), box: attached ?? wanted, tokenFile });
  writeFileSync(workers, '{"workers": []}\n');
  if (config === undefined) {
    console.error(`heavy work stays on this machine: ${why}`);
    writeFileSync(cloud, '{}\n');
  } else {
    writeFileSync(tokenFile, env.FUSHI_CLOUD_TOKEN.trim(), { mode: 0o600 });
    chmodSync(tokenFile, 0o600);
    writeFileSync(cloud, `${JSON.stringify(config, null, 2)}\n`);
    try {
      execFileSync('git', ['ls-remote', config.box, 'HEAD'], {
        cwd: os.tmpdir(),
        env: { ...env, GIT_TERMINAL_PROMPT: '0' },
        stdio: 'pipe',
        timeout: 30000,
      });
    } catch {
      console.error(`the mailbox ${slug(wanted)} cannot be read: is it among the session's repositories?`);
    }
  }
  console.log(`FUSHI_SESSION_CHECKOUT=${checkout}`);
  console.log(`FUSHI_DIST_CONFIG=${workers}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.argv[2] === '--install') install(os.homedir());
  else if (process.argv[2] === '--configure') configure(process.env, os.homedir(), process.env.CLAUDE_PROJECT_DIR ?? process.cwd());
  else {
    console.error('usage: session.mjs --install | --configure');
    process.exit(64);
  }
}
