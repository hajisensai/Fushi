#!/usr/bin/env node
// Local machines only: install the PreToolUse command adapter in both hosts.
// No startup actions, changes to permissions or changes to hook trust.
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const ours = /^node (?:"[^"]+\/tool\/claude_hooks\/require_heavy_lease\.mjs"|\S+\/tool\/claude_hooks\/require_heavy_lease\.mjs)(?: --codex)?$/;

export function withHeavyHook(settings, host, dir = here) {
  if (!['codex', 'claude'].includes(host)) throw new Error('expected codex or claude');
  const script = path.join(dir, 'require_heavy_lease.mjs').replaceAll('\\', '/');
  if (/[\r\n"$`%]/.test(script)) throw new Error('the hook requires a literal installation path');
  const codex = host === 'codex';
  const out = structuredClone(settings);
  out.hooks ??= {};
  const entries = out.hooks.PreToolUse ?? [];
  const keep = entries.flatMap((entry) => {
    if (!Array.isArray(entry.hooks)) return [entry];
    const hooks = entry.hooks.filter((h) => !(h.type === 'command' &&
      typeof h.command === 'string' && ours.test(h.command.replaceAll('\\', '/'))));
    if (hooks.length === entry.hooks.length) return [entry];
    return hooks.length === 0 ? [] : [{ ...entry, hooks }];
  });
  keep.push({
    matcher: codex ? '^Bash$' : 'Bash|PowerShell',
    hooks: [{ type: 'command', command: 'node "' + script + '"' + (codex ? ' --codex' : ''), timeout: 10 }],
  });
  out.hooks.PreToolUse = keep;
  return out;
}

export function installPlan(home, env) {
  const files = {
    codex: path.join(env.CODEX_HOME || path.join(home, '.codex'), 'hooks.json'),
    claude: path.join(env.CLAUDE_CONFIG_DIR || path.join(home, '.claude'), 'settings.json'),
  };
  return Object.entries(files).map(([host, file]) => {
    const old = existsSync(file) ? readFileSync(file, 'utf8') : null;
    const settings = old === null ? {} : JSON.parse(old.replace(/^\uFEFF/, ''));
    if (!settings || typeof settings !== 'object' || Array.isArray(settings)) throw new Error('invalid ' + host + ' settings');
    const next = withHeavyHook(settings, host);
    const changed = JSON.stringify(next) !== JSON.stringify(settings);
    return { file, host, old, next, changed };
  });
}

export function install({ file, old, next, changed }) {
  if (!changed) return;
  mkdirSync(path.dirname(file), { recursive: true });
  const tmp = file + '.heavy-' + process.pid + '.tmp';
  writeFileSync(tmp, JSON.stringify(next, null, 2) + '\n', { flag: 'wx', mode: 0o600 });
  try {
    if ((existsSync(file) ? readFileSync(file, 'utf8') : null) !== old) {
      throw new Error('settings changed during installation: ' + file);
    }
    renameSync(tmp, file);
  } finally {
    rmSync(tmp, { force: true });
  }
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
  if (mode === '--install') {
    const { dartOf } = await import('./heavy_exec.mjs');
    if (!dartOf(path.resolve(here, '../..'))) throw new Error('bootstrap this checkout first');
  }
  for (const item of installPlan(os.homedir(), process.env)) {
    if (mode === '--install') install(item);
    const status = !item.changed ? 'current' : mode === '--install' ? 'installed' : 'not installed here';
    console.log(item.host + ' PreToolUse ' + status);
    if (item.changed && mode === '--check') process.exitCode = 1;
  }
  console.log('Check /hooks in Codex for any pending trust review. No trust or permissions were changed.');
}
