#!/usr/bin/env node
// Local machines only: the hooks of this directory in the user settings of both hosts, each naming its file in the main
// checkout (hook_settings.mjs). Codex: require_heavy_lease.mjs --codex. Claude Code: command_hook.mjs, and the hook
// its refusals rely on, subagent_hold_stop.mjs, with the limits that one needs. What these replace is taken out in the
// same write: two hooks that rewrite one command overwrite each other. ci_red_watch.mjs is not added here (it installs
// itself, for maintainers), only led to the checkout when it is there.
// No startup actions, changes to permissions or changes to hook trust.
import { copyFileSync, existsSync, readFileSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { SUBAGENT_WAIT_FLAG } from './command_hook.mjs';
import { mainCheckout } from './heavy_guest.mjs';
import {
  differences, hookCommand, OLD_COPIES, oldCopy, replaceSettings, runsCopy, runsOneOf, sharedCopies, without,
} from './hook_settings.mjs';
import { FULL_HOLD_FLAG, HOLD_MS, LIMITS_BACKUP, STALL_ENV } from './subagent_hold_stop.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));

const CODEX_HOOK = 'require_heavy_lease.mjs';
const CLAUDE_HOOK = 'command_hook.mjs';
const HOLD_HOOK = 'subagent_hold_stop.mjs';
const RED_HOOK = 'ci_red_watch.mjs';
/** Each rewrote commands as a hook of its own before CLAUDE_HOOK had them as its steps. */
const FORMER = ['bash_static_path_rewriter.py', 'subagent_wait_slice.mjs', CODEX_HOOK];

/**
 * The least each limit of Claude Code has to be: how often in a row a stop hook may answer "keep going" (default 8), and
 * how long a subagent may show no progress (default 600 s), which has to outlast the hold and its hook timeout.
 */
const LIMITS = { CLAUDE_CODE_STOP_HOOK_BLOCK_CAP: 1000, [STALL_ENV]: HOLD_MS + 5 * 60 * 1000 };

/** [settings] with the one hook of [host] that may rewrite a shell command, and none of those it replaces. */
export function withHeavyHook(settings, host, dir = here, { subagentWait = false } = {}) {
  if (!['codex', 'claude'].includes(host)) throw new Error('expected codex or claude');
  const codex = host === 'codex';
  const entry = {
    matcher: codex ? '^Bash$' : 'Bash|PowerShell',
    hooks: [{
      type: 'command',
      command: codex ? hookCommand(dir, CODEX_HOOK, ['--codex'])
        : hookCommand(dir, CLAUDE_HOOK, subagentWait ? [SUBAGENT_WAIT_FLAG] : []),
      timeout: 10,
    }],
  };
  const ours = (h) => runsOneOf(h, codex ? [CODEX_HOOK] : [CLAUDE_HOOK, ...FORMER]);
  const out = structuredClone(settings);
  out.hooks ??= {};
  const entries = out.hooks.PreToolUse ?? [];
  const found = entries.filter((e) => Array.isArray(e?.hooks) && e.hooks.some(ours));
  if (found.length === 1 && JSON.stringify(found[0]) === JSON.stringify(entry)) return out;
  out.hooks.PreToolUse = [...without(entries, ours), entry];
  return out;
}

/** [settings] of Claude Code on a local machine with all that belongs together. */
export function withLocalHooks(settings, dir = here) {
  const out = withHeavyHook(settings, 'claude', dir, { subagentWait: true });
  const hold = { type: 'command', command: hookCommand(dir, HOLD_HOOK, [FULL_HOLD_FLAG]), timeout: HOLD_MS / 1000 + 60 };
  const stops = out.hooks.SubagentStop ?? [];
  // In place, with what the user added to it (a statusMessage).
  const first = stops.flatMap((e) => e?.hooks ?? []).find((h) => runsOneOf(h, [HOLD_HOOK]));
  if (first) Object.assign(first, hold);
  out.hooks.SubagentStop = first
    ? without(stops, (h) => h !== first && runsOneOf(h, [HOLD_HOOK])) : [...stops, { hooks: [hold] }];
  for (const h of (out.hooks.PostToolUse ?? []).flatMap((e) => e?.hooks ?? [])) {
    if (runsOneOf(h, [RED_HOOK])) h.command = hookCommand(dir, RED_HOOK);
  }
  for (const [name, least] of Object.entries(LIMITS)) {
    if (!(Number(out.env?.[name]) >= least)) out.env = { ...out.env, [name]: String(least) };
  }
  return out;
}

/** Whether [next] raises what subagent_hold_stop.mjs may take of a subagent that runs already (its holdLimit). */
function raisesLimits(settings, next) {
  const limits = (s) => JSON.stringify([Object.keys(LIMITS).map((name) => s.env?.[name]),
    (s.hooks?.SubagentStop ?? []).flatMap((e) => e?.hooks ?? []).filter((h) => runsOneOf(h, [HOLD_HOOK]))
      .map((h) => [h.timeout, h.command.includes(FULL_HOLD_FLAG)])]);
  return limits(settings) !== limits(next);
}

export function installPlan(home, env, dir = here) {
  const files = {
    codex: path.join(env.CODEX_HOME || path.join(home, '.codex'), 'hooks.json'),
    claude: path.join(env.CLAUDE_CONFIG_DIR || path.join(home, '.claude'), 'settings.json'),
  };
  return Object.entries(files).map(([host, file]) => {
    const old = existsSync(file) ? readFileSync(file, 'utf8') : null;
    const settings = old === null ? {} : JSON.parse(old.replace(/^\uFEFF/, ''));
    if (!settings || typeof settings !== 'object' || Array.isArray(settings)) throw new Error('invalid ' + host + ' settings');
    const claude = host === 'claude';
    const next = claude ? withLocalHooks(settings, dir) : withHeavyHook(settings, host, dir);
    const claudeDir = path.dirname(file);
    const stale = claude ? sharedCopies(claudeDir, dir).filter((c) => !c.current) : [];
    const unused = claude ? OLD_COPIES.filter((f) => oldCopy(claudeDir, f) !== null) : [];
    const registered = JSON.stringify(next) === JSON.stringify(settings);
    return {
      file, host, old, next, stale, registered, changed: !registered || stale.length > 0,
      limits: claude && raisesLimits(settings, next),
      changes: [...differences(settings, next), ...stale.map((c) => `~ ${c.to} differs from ${c.from}`)],
      unused: unused.map((f) => path.join(claudeDir, 'hooks', f)),
    };
  });
}

export function install({ file, old, next, registered, limits, stale }) {
  if (!registered) replaceSettings({ file, old, next });
  // Its time tells subagent_hold_stop.mjs since when the limits hold.
  if (limits) writeFileSync(path.join(path.dirname(file), LIMITS_BACKUP), old ?? '{}', { mode: 0o600 });
  for (const { from, to } of stale) copyFileSync(from, to);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const mode = process.argv[2] ?? '--check';
  if (mode === '--prepare') {
    const { dartOf, installation } = await import('./heavy_projects.mjs');
    const { prepareEntries } = await import('./heavy_kernel.mjs');
    const dart = dartOf(installation);
    if (!dart) throw new Error('bootstrap this checkout first');
    prepareEntries(dart);
    const { clientOf } = await import('./heavy_client.mjs');
    for (const name of ['heavy', 'dist_test']) clientOf(name, installation, dart);
    console.log('Local scheduler entries prepared. No settings changed.');
    process.exit(0);
  }
  if (!['--check', '--install'].includes(mode)) {
    console.error('usage: node tool/claude_hooks/install_heavy_hooks.mjs [--check | --install | --prepare]');
    process.exit(64);
  }
  // A linked worktree is deleted some day, and its hooks with it.
  const checkout = mainCheckout(path.resolve(here, '../..'));
  const dir = path.join(checkout, 'tool', 'claude_hooks');
  if (!existsSync(path.join(dir, CLAUDE_HOOK))) {
    throw new Error(`${checkout} has no tool/claude_hooks/${CLAUDE_HOOK} yet: bring it up to date first`);
  }
  if (mode === '--install') {
    const { dartOf } = await import('./heavy_exec.mjs');
    if (!dartOf(checkout)) throw new Error(`bootstrap ${checkout} first`);
  }
  for (const item of installPlan(os.homedir(), process.env, dir)) {
    if (item.changed && mode === '--install') install(item);
    const status = !item.changed ? 'current' : mode === '--install' ? 'installed' : 'not installed here';
    console.log([`${item.host} hooks ${status}`, ...item.changes].join('\n  '));
    if (item.unused.length) console.log(['old copies, run by no hook any more once installed:', ...item.unused].join('\n  '));
    if (item.changed && mode === '--check') process.exitCode = 1;
  }
  console.log('Check /hooks in Codex for any pending trust review. No trust or permissions were changed.');
}
