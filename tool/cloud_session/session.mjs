#!/usr/bin/env node
// A cloud environment's writing session (docs/agent/cloud-units.md).
// A session that can launch machines schedules them itself (standalone). Shared
// ones submit through the handoff mailbox. Owner credentials stay on the owner machine.
//
//   session.mjs --install [claude|codex]      setup.sh, once per environment
//   session.mjs --configure [claude|codex]    start.sh, on every SessionStart; again once a mailbox is attached
//   session.mjs --activate <checkout>          once the dependencies are ready

import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { accessSync, constants, existsSync, lstatSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync,
  writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { withHeavyHook } from '../claude_hooks/install_heavy_hooks.mjs';
import { bypassSession, clearCloudTokens, sessionDir, sessionFile, sessionPaths, sessionWorkers } from './environment.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SEED = path.resolve(HERE, '..', '..');
const HOSTS = ['claude', 'codex'];

// Preserve the existing policy of the disposable Claude environment only.
export const ALLOWED = ['Bash', 'Edit', 'Write', 'NotebookEdit', 'WebFetch', 'WebSearch'];

function quoted(file) {
  return '"' + file.replaceAll('\\', '/').replace(/["$`]/g, '\\$&') + '"';
}

/** Reinstall in place even when the cached seed changed paths, preserving unrelated hooks and settings. */
export function withSession(settings, here = HERE, host = 'claude') {
  if (!HOSTS.includes(host)) throw new Error('expected claude or codex');
  const codex = host === 'codex';
  const out = structuredClone(settings);
  if (!codex) {
    out.permissions ??= {};
    out.permissions.allow = [...new Set([...(out.permissions.allow ?? []), ...ALLOWED])];
  }
  out.hooks ??= {};
  const replace = (event, owned, command, timeout, matcher) => {
    const entries = out.hooks[event] ?? [];
    out.hooks[event] = entries.flatMap((entry) => {
      const hooks = entry.hooks?.filter((h) => !owned.test(h.command));
      if (hooks?.length === entry.hooks?.length) return [entry];
      return hooks.length === 0 ? [] : [{ ...entry, hooks }];
    });
    const entry = { hooks: [{ type: 'command', command, timeout }] };
    if (matcher) entry.matcher = matcher;
    out.hooks[event].push(entry);
  };
  const start = quoted(path.join(here, 'start.sh'));
  replace('SessionStart', /^bash ".*\/tool\/cloud_session\/start\.sh"(?: claude| codex)?$/,
    `bash ${start} ${host}`, 600);
  // Red CI finds its way back here, too (ci_red_watch.mjs, 3.). It reads no network: 20 s are plenty.
  if (!codex) {
    replace('PostToolUse', /ci_red_watch\.mjs"$/,
      `node ${quoted(path.resolve(here, '..', 'claude_hooks', 'ci_red_watch.mjs'))}`, 20, 'Bash');
  }
  return withHeavyHook(out, host, path.join(here, '..', 'claude_hooks'));
}

// The daemon notices changes by mtime. It must never read half a config.
function writePrivate(file, text) {
  // Reopening an unchanged session must not reset a trigger's cooldown.
  const old = lstatSync(file, { throwIfNoEntry: false });
  if (old?.isFile() && (process.platform === 'win32' || (old.mode & 0o777) === 0o600) &&
      readFileSync(file, 'utf8') === text) return;
  const tmp = `${file}.${randomBytes(8).toString('hex')}.tmp`;
  try {
    writeFileSync(tmp, text, { mode: 0o600, flag: 'wx' });
    renameSync(tmp, file);
  } finally {
    rmSync(tmp, { force: true });
  }
}

function writeConfig(file, value) {
  if (value) writePrivate(file, `${JSON.stringify(value, null, 2)}\n`);
  else rmSync(file, { force: true });
}

function install(home, env, host) {
  const file = host === 'codex'
    ? path.join(env.CODEX_HOME || path.join(home, '.codex'), 'hooks.json')
    : path.join(home, '.claude', 'settings.json');
  const old = existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : {};
  mkdirSync(path.dirname(file), { recursive: true });
  writeConfig(file, withSession(old, HERE, host));
  if (host === 'codex') console.log('Review and trust the two Fushi hooks in Codex before using this environment.');
}

const slug = (url) =>
  url.trim().toLowerCase().replace(/\/+$/, '').replace(/\.git$/, '').split(/[/:]/).slice(-2).join('/');

function originOf(dir, env) {
  try {
    return execFileSync('git', ['-C', dir, 'remote', 'get-url', 'origin'], { env, encoding: 'utf8', stdio: 'pipe' }).trim();
  } catch {
    return null;
  }
}

/** From a subdirectory or a worktree, start at its own Git root. Also handle the multi-repo parent as cwd. */
export function checkouts(from) {
  const inside = (dir) => {
    try {
      return readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory()).map((e) => path.join(dir, e.name));
    } catch {
      return [];
    }
  };
  const git = (dir) => existsSync(path.join(dir, '.git'));
  const cwd = path.resolve(from);
  for (let dir = cwd; dir !== path.dirname(dir); dir = path.dirname(dir)) {
    if (git(dir)) return [...new Set([dir, ...inside(path.dirname(dir)), ...inside(dir)])].filter(git);
  }
  return [...new Set([...inside(cwd), ...inside(path.dirname(cwd))])].filter(git);
}

/** A desk is replaced before the 7 day cleanup in sched_cloud_box.dart. */
export function deskFor(old, now = new Date(), random = randomBytes(4).toString('hex')) {
  const day = (d) => d.toISOString().slice(0, 10).replaceAll('-', '');
  const m = /^d(\d{8})x[0-9a-f]{8}$/.exec(old ?? '');
  if (m && m[1] <= day(now) && m[1] > day(new Date(now.getTime() - 4 * 86400000))) return old;
  return `d${day(now)}x${random}`;
}

function pool(env, prefix, required, { desk, box }) {
  const missing = required.filter((k) => !env[k]?.trim());
  if (missing.length) return { why: `the environment has no ${missing.join(', ')}` };
  const key = `${prefix}_MACHINES`;
  // Of the pool, which all schedulers with this mailbox have in common (BUG-7018): a session that sees fewer
  // places than the others would find them taken and ask for no other.
  const machines = Number(env[key] ?? 16);
  if (!Number.isInteger(machines) || machines < 1 || machines > 16) return { why: `${key} must be 1..16` };
  if (!box || box.startsWith('-') || /[\r\n]/.test(box) ||
      /\/fushi-(?:cloud|codex)-box$/.test(slug(box))) {
    return { why: `${prefix}_BOX must be a dedicated session mailbox` };
  }
  return { config: { machines, box, desk, sparing: false, countForCi: false } };
}

// Numbering starts with the original unsuffixed pair. Gaps are intentional:
// removing one credential never changes any of the other token paths.
function triggerSuffixes(env) {
  const suffixes = new Set();
  for (const name of Object.keys(env)) {
    const match = /^FUSHI_CLOUD_(?:FIRE_URL|TOKEN)(_\d+)?$/.exec(name);
    if (match) suffixes.add(match[1] ?? '');
  }
  return [...suffixes].sort((a, b) => Number(a.slice(1)) - Number(b.slice(1)));
}

/** The public config and the names of the variables to save, never their values. */
export function cloudConfig(env, at, submitOnly = false) {
  const base = pool(submitOnly ? { FUSHI_CLOUD_BOX: env.FUSHI_CLOUD_BOX } : env,
    'FUSHI_CLOUD', ['FUSHI_CLOUD_BOX'], at);
  if (base.why) return base;
  if (!/^(?:https:\/\/github\.com\/|(?:ssh:\/\/)?git@github\.com[/:])[a-zA-Z0-9-]+\/[a-zA-Z0-9_.-]+\/*$/i
      .test(env.FUSHI_CLOUD_BOX.trim())) {
    return { why: 'FUSHI_CLOUD_BOX must name a dedicated GitHub repository' };
  }
  if (submitOnly) return base;
  const warnings = [];
  const accounts = [];
  const tokenSources = new Map();
  for (const suffix of triggerSuffixes(env)) {
    const url = `FUSHI_CLOUD_FIRE_URL${suffix}`;
    const key = `FUSHI_CLOUD_TOKEN${suffix}`;
    const fireUrl = env[url]?.trim();
    const token = env[key]?.trim();
    if (suffix && (!/^_(?:[2-9]|[1-9]\d+)$/.test(suffix) || !Number.isSafeInteger(Number(suffix.slice(1))))) {
      warnings.push(`${url} needs a number starting at 2`);
    } else if (!fireUrl || !token) {
      warnings.push(`the environment has no ${!fireUrl ? url : key}`);
    } else if (!/^https:\/\/api\.anthropic\.com\/[a-zA-Z0-9_/-]+\/fire$/.test(fireUrl)) {
      warnings.push(`${url} must be the Anthropic routine trigger`);
    } else if (!/^[!-~]+$/.test(token)) {
      warnings.push(`${key} must be a single token`);
    } else if (accounts.some((account) => account.fireUrl === fireUrl)) {
      warnings.push(`${url} duplicates an earlier trigger`);
    } else {
      const tokenFile = at.tokenFile + suffix;
      accounts.push({ fireUrl, tokenFile });
      tokenSources.set(tokenFile, key);
    }
  }
  const [first, ...extra] = accounts;
  if (!first) return { why: warnings.join(', ') || 'the environment has no FUSHI_CLOUD_FIRE_URL, FUSHI_CLOUD_TOKEN' };
  const config = { ...base.config, ...first };
  // When Git uses a mounted proxy, keep the separately configured GitHub
  // identity so the project consent check can verify that exact destination.
  if (at.box !== env.FUSHI_CLOUD_BOX.trim()) {
    config.projectRepository = slug(env.FUSHI_CLOUD_BOX);
  }
  if (extra.length) config.accounts = extra;
  return { config, tokenSources, warnings };
}

// Only remove our own generated files. Never take a deletion target from
// a previous JSON config, even when that config says it came from here.
function saveClaude(file, config, sources, env) {
  if (config) {
    for (const [target, key] of sources) writePrivate(target, env[key].trim());
  }
  writeConfig(file, config);
  const dir = path.dirname(file);
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (!entry.isFile() || !/^token(?:_(?:[2-9]|[1-9]\d+))?$/.test(entry.name)) continue;
    const target = path.join(dir, entry.name);
    if (!config || !sources.has(target)) rmSync(target, { force: true });
  }
}

/** The Codex CLI identifies its repository by this exact GitHub URL, never a proxy's origin. */
export function codexConfig(env, at) {
  const base = pool(env, 'FUSHI_CODEX', ['FUSHI_CODEX_BOX', 'FUSHI_CODEX_ENV'], at);
  if (base.why) return base;
  if (!/^https:\/\/github\.com\/[a-zA-Z0-9-]+\/[a-zA-Z0-9_.-]+\.git$/.test(at.box)) {
    return { why: 'FUSHI_CODEX_BOX must be https://github.com/OWNER/REPO.git' };
  }
  if (slug(at.box) === slug(env.FUSHI_CLOUD_BOX ?? '')) return { why: 'Codex needs a separate session mailbox' };
  const id = env.FUSHI_CODEX_ENV.trim();
  if (!/^(?:[a-zA-Z0-9_-]+~)?asenvcfg_[a-zA-Z0-9_-]+$/.test(id) || id.endsWith('asenvcfg_base')) {
    return { why: 'FUSHI_CODEX_ENV must be a saved cloud environment ID' };
  }
  return { config: { ...base.config, env: id } };
}

function hasCodex(env) {
  const exe = process.platform === 'win32' ? 'codex.exe' : 'codex';
  return (env.PATH || '').split(path.delimiter).some((dir) => {
    if (!path.isAbsolute(dir)) return false;
    try {
      accessSync(path.join(dir, exe), constants.X_OK);
      return true;
    } catch {
      return false;
    }
  });
}

/** Why git could not read the mailbox, as one line without the address or anything secret in it. */
export function mailboxFailure(error) {
  if (error?.code === 'ETIMEDOUT' || error?.signal) return 'no answer within 30 s';
  const said = String(error?.stderr ?? '');
  if (/could not read Username|Authentication failed|Repository not found|Permission denied|\b(?:401|403|404)\b/i.test(said)) {
    return 'no access';
  }
  return `git exited with ${error?.status ?? error?.code ?? 'an error'}`;
}

/**
 * What the session has to do about a mailbox it cannot read. A Claude cloud session reaches only the repositories
 * attached to it, and the agent can attach one itself. Left in the log alone, every job silently stayed on this
 * machine (BUG-NNNN).
 */
export function mailboxNote(provider, box, failure, env, seed = SEED) {
  const repo = slug(box);
  const what = `The ${provider} mailbox ${repo} cannot be read (${failure}), so jobs stay on this machine.`;
  if (env.CLAUDE_CODE_REMOTE !== 'true' || failure !== 'no access') return what;
  const [owner, name] = repo.split('/');
  return `${what} The user configured it for this environment: attach it now with the add_repo tool ` +
    `(owner ${owner}, repo ${name}, access push; no clone is needed), then run in the working repository: ` +
    `FUSHI_SESSION_FRESH=1 bash ${quoted(path.join(seed, 'tool', 'cloud_session', 'start.sh'))} claude < /dev/null. ` +
    'If it cannot be attached, tell the user.';
}

function usable(provider, result, env, notes) {
  if (result.why) {
    console.error(`${provider}: ${result.why}`);
    return null;
  }
  if (provider === 'codex' && !hasCodex(env)) {
    console.error('codex: no Codex CLI on PATH in this environment');
    return null;
  }
  try {
    execFileSync('git', ['ls-remote', '--', result.config.box, 'HEAD'], {
      cwd: os.tmpdir(),
      env,
      stdio: 'pipe',
      timeout: 30000,
    });
    return result.config;
  } catch (e) {
    const failure = mailboxFailure(e);
    console.error(`${provider}: cannot read its session mailbox (${failure}), check repository access`);
    notes.push(mailboxNote(provider, result.config.box, failure, env));
    return null;
  }
}

/** True when the environment holds all it takes to launch machines from here. */
function canLaunch(env) {
  const at = { desk: '', box: env.FUSHI_CLOUD_BOX, tokenFile: '' };
  if (!cloudConfig(env, at).why) return true;
  return hasCodex(env) && !codexConfig(env, { desk: '', box: env.FUSHI_CODEX_BOX?.trim() }).why;
}

/**
 * Who assigns this session's cloud jobs, and what the user should hear about it (never a value of a token).
 * A cloud session uses its own scheduler. The one on the owner's machine is for that machine, and takes
 * a session's jobs only when asked to, or when the environment cannot launch machines itself.
 */
export function schedulerMode(env, checkout) {
  const notes = [];
  if (!env.FUSHI_CLOUD_BOX?.trim()) return { shared: false, notes };
  const set = env.FUSHI_SESSION_SCHEDULER?.trim() || '';
  if (set && !['shared', 'standalone'].includes(set)) {
    notes.push('FUSHI_SESSION_SCHEDULER must be shared or standalone. Its value is ignored.');
  }
  const own = set === 'standalone' || (set !== 'shared' && canLaunch(env));
  if (own) return { shared: false, notes };
  // The commands run the checkout's own scheduler, not the seed's.
  if (!existsSync(path.join(checkout, 'fushi', 'tool', 'sched', 'sched_session_queue.dart'))) {
    notes.push(`${checkout} is too old for the owner's shared scheduler: merge develop and restart the session. ` +
      'Until then only the pools configured in this session are used.');
    return { shared: false, notes };
  }
  const ignored = Object.keys(env).filter((k) => env[k]?.trim() &&
    /^FUSHI_(?:CLOUD_(?:FIRE_URL|TOKEN)(?:_\d+)?|CLOUD_MACHINES|CODEX_(?:BOX|ENV|MACHINES))$/.test(k)).sort();
  if (ignored.length) {
    notes.push(`Ignored in shared mode, the owner's machine sets the pools: ${ignored.join(', ')}. ` +
      'To launch machines from this session set FUSHI_SESSION_SCHEDULER=standalone.');
  }
  return { shared: true, notes };
}

function oldDesk(file) {
  if (!existsSync(file)) return undefined;
  try {
    return JSON.parse(readFileSync(file, 'utf8'))?.desk;
  } catch (e) {
    if (!(e instanceof SyntaxError)) throw e;
    return undefined;
  }
}

function configure(env, home, from) {
  const bypass = bypassSession(env, home);
  if (bypass) throw new Error(bypass);
  const dir = sessionDir(home);
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  rmSync(sessionFile(home), { force: true });
  const cloud = path.join(dir, 'cloud.local.json');
  const other = path.join(dir, 'codex.local.json');
  const tokenFile = path.join(dir, 'token');
  const relayFile = sessionWorkers(home) + '.session';
  const desk = deskFor(oldDesk(relayFile) ?? oldDesk(cloud) ?? oldDesk(other));
  const repos = checkouts(from);
  // A guest uses the installed seed, even when a Fushi checkout is a sibling.
  const cwd = path.resolve(from);
  const own = repos.find((d) => cwd === d || cwd.startsWith(d + path.sep));
  const checkout = (own ? [own] : repos.filter((d) => path.dirname(d) === cwd))
    .find((d) => existsSync(path.join(d, 'fushi', 'tool', 'heavy.dart'))) ?? SEED;
  const wanted = env.FUSHI_CLOUD_BOX?.trim() ?? '';
  const gitEnv = { ...env, GIT_TERMINAL_PROMPT: '0' };
  clearCloudTokens(gitEnv);
  const attached = wanted && repos.map((dir) => originOf(dir, gitEnv))
    .find((o) => o && slug(o) === slug(wanted) && (/^https?:\/\//.test(o) || path.isAbsolute(o)));
  const { shared, notes } = schedulerMode(env, checkout);
  const at = { desk, box: attached || wanted, tokenFile };
  // A shared session only submits jobs. It must never retain launcher
  // credentials or start a competing pool, even when the mailbox is down.
  const relay = shared && usable('shared', cloudConfig(env, at, true), gitEnv, notes);
  writeConfig(relayFile, relay && { desk, box: relay.box });
  const triggers = shared ? {} : cloudConfig(env, at);
  for (const why of triggers.warnings ?? []) console.error(`claude: ${why}`);
  const claude = !shared && usable('claude', triggers, gitEnv, notes);
  const codex = !shared && usable('codex', codexConfig(env, { desk, box: env.FUSHI_CODEX_BOX?.trim() }), gitEnv, notes);
  saveClaude(cloud, claude, triggers.tokenSources, env);
  writeConfig(other, codex);
  writeConfig(sessionWorkers(home), { workers: [] });
  console.log(`FUSHI_SESSION_CHECKOUT=${checkout}`);
  console.log(`FUSHI_DIST_CONFIG=${sessionWorkers(home)}`);
  console.log(`FUSHI_SESSION_PROVIDERS=${[relay && 'shared', claude && 'claude', codex && 'codex'].filter(Boolean).join(',')}`);
  for (const note of notes) console.log(`FUSHI_SESSION_NOTE=${note}`);
}

async function activate(env, home, checkout) {
  const runner = path.join(HERE, '..', 'claude_hooks', 'heavy_exec.mjs');
  const paths = sessionPaths(runner, env);
  const { dartOf } = await import('../claude_hooks/heavy_exec.mjs');
  if (!existsSync(sessionWorkers(home)) || !dartOf(SEED) || !dartOf(checkout)) {
    throw new Error('the installed seed or active checkout has no usable Dart SDK');
  }
  writeConfig(sessionFile(home), paths);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [, , action, arg = 'claude'] = process.argv;
  if (action === '--install' && HOSTS.includes(arg)) install(os.homedir(), process.env, arg);
  else if (action === '--configure' && HOSTS.includes(arg)) {
    const input = process.argv[4] === '--hook' && !process.stdin.isTTY ? readFileSync(0, 'utf8').trim() : '';
    const cwd = (arg === 'claude' && process.env.CLAUDE_PROJECT_DIR) || (input && JSON.parse(input)?.cwd);
    configure(process.env, os.homedir(), typeof cwd === 'string' && path.isAbsolute(cwd) ? cwd : process.cwd());
  } else if (action === '--activate' && path.isAbsolute(arg)) await activate(process.env, os.homedir(), arg);
  else {
    console.error('usage: session.mjs --install | --configure [claude|codex] | --activate <checkout>');
    process.exit(64);
  }
}
