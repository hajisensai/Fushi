// The hooks of this directory in a user's Claude Code / Codex settings.
//
// A registered hook names the file in the main checkout. Until 2027-01 some were copied to ~/.claude/hooks/ and the
// copy registered: a fix reached a machine only when somebody ran the installer there again (BUG-6994's did not for
// days). Nothing is copied any more, except what a hook of the user's own imports ([sharedCopies]).

import { existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';

/** What earlier installers copied to ~/.claude/hooks/, and the rewriter that became static_path.mjs. */
export const OLD_COPIES = ['bash_static_path_rewriter.py', 'ci_red_watch.mjs', 'foreground_wait.mjs', 'heavy_commands.json',
  'shell_inner.mjs', 'subagent_hold_stop.mjs', 'subagent_wait_slice.mjs'];
/** Copied as well, and imported by hooks of the user's own (deny_broad_search.mjs). */
const SHARED = ['shell_segments.mjs'];

const copiesIn = (/** @type {string} */ claudeDir) => path.join(claudeDir, 'hooks');

/** The script a hook's [command] starts, `/` only, when it is nothing but an interpreter, a script and flags. */
export function hookScript(command) {
  if (typeof command !== 'string') return null;
  const m = /^(?:\S*[\\/])?(?:node|python3?|py)(?:\.exe)?(?:\s+-\w+)*\s+(?:"([^"]+)"|([^\s"]+))(?:\s+--[\w-]+)*\s*$/.exec(command);
  return m === null ? null : (m[1] ?? m[2]).replaceAll('\\', '/');
}

/** Whether [hook] is one of ours that runs one of [files]: from a checkout, or from the copies of before. */
export function runsOneOf(hook, files) {
  const [name, dir, above] = (hook?.type === 'command' ? hookScript(hook.command) ?? '' : '').split('/').reverse();
  return files.includes(name) && (dir === 'hooks' || (dir === 'claude_hooks' && above === 'tool'));
}

/** `node "<dir>/<file>" <flags>`. */
export function hookCommand(dir, file, flags = []) {
  const script = path.join(dir, file).replaceAll('\\', '/');
  if (/[\r\n"$`%]/.test(script)) throw new Error('the hook requires a literal installation path');
  return [`node "${script}"`, ...flags].join(' ');
}

/** Every hook in [settings], with where it stands. */
export function allHooks(settings) {
  return Object.entries(settings?.hooks ?? {}).flatMap(([event, entries]) => (Array.isArray(entries) ? entries : []).flatMap(
    (entry) => (Array.isArray(entry?.hooks) ? entry.hooks : []).map((hook) => ({ event, matcher: entry.matcher, hook }))));
}

/** [entries] without the hooks [of] says yes to, and without the entries that leaves empty. */
export function without(entries, of) {
  return entries.flatMap((entry) => {
    if (!Array.isArray(entry?.hooks)) return [entry];
    const hooks = entry.hooks.filter((h) => !of(h));
    if (hooks.length === entry.hooks.length) return [entry];
    return hooks.length === 0 ? [] : [{ ...entry, hooks }];
  });
}

/** What [next] changes about the hooks and limits of [settings], one line each. */
export function differences(settings, next) {
  const lines = (s) => [
    ...allHooks(s).map(({ event, matcher, hook }) =>
      `${event}${matcher ? ` ${matcher}` : ''}: ${hook.command ?? hook.type}${hook.timeout ? ` (${hook.timeout} s)` : ''}`),
    ...Object.entries(s.env ?? {}).map(([name, value]) => `env ${name}=${value}`),
  ];
  const [was, is] = [lines(settings), lines(next)];
  return [...was.filter((l) => !is.includes(l)).map((l) => `- ${l}`), ...is.filter((l) => !was.includes(l)).map((l) => `+ ${l}`)];
}

/** Writes [next] over [file], unless that is not [old] any more; [old] stays as [backup]. */
export function replaceSettings({ file, old, next }, backup = `${file}.bak-heavy-hooks`) {
  mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.heavy-${process.pid}.tmp`;
  writeFileSync(tmp, `${JSON.stringify(next, null, 2)}\n`, { flag: 'wx', mode: 0o600 });
  try {
    if ((existsSync(file) ? readFileSync(file, 'utf8') : null) !== old) {
      throw new Error(`settings changed during installation: ${file}`);
    }
    if (old !== null) writeFileSync(backup, old, { mode: 0o600 });
    renameSync(tmp, file);
  } finally {
    rmSync(tmp, { force: true });
  }
}

/** The copy of [file] an earlier installer left, or null. */
export function oldCopy(claudeDir, file) {
  const copy = path.join(copiesIn(claudeDir), file);
  return existsSync(copy) ? copy : null;
}

/** Whether [hook] runs such a copy. */
export const runsCopy = (claudeDir, hook) =>
  path.resolve(path.dirname(hookScript(hook?.command) ?? claudeDir)) === path.resolve(copiesIn(claudeDir));

/** The copies in ~/.claude/hooks/ that hooks of the user's own import, next to the files of [dir] they come from. */
export function sharedCopies(claudeDir, dir) {
  const at = copiesIn(claudeDir);
  const own = (existsSync(at) ? readdirSync(at) : [])
    .filter((f) => /\.[cm]?js$/.test(f) && !OLD_COPIES.includes(f) && !SHARED.includes(f))
    .map((f) => readFileSync(path.join(at, f), 'utf8'));
  return SHARED.filter((f) => own.some((text) => text.includes(`'./${f}'`) || text.includes(`"./${f}"`))).map((f) => {
    const [from, to] = [path.join(dir, f), path.join(at, f)];
    return { from, to, current: existsSync(to) && readFileSync(to).equals(readFileSync(from)) };
  });
}
