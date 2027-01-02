// Other repositories whose heavy work goes through this one's scheduler as well: `guests` of heavy_commands.json,
// written from fushi/tool/test_flow/heavy_commands.dart kHeavyGuestRepos. The same decision as heavyGuestTarget in
// fushi/tool/test_flow/heavy_guest.dart: which checkout a command is about, by --manifest-path or the script's path
// before the directory it is typed in.

import { existsSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';

import { LIST } from './shell_inner.mjs';
import { exeName } from './shell_segments.mjs';

export { LIST };

/** The closest checkout, including a linked worktree. Never cross a nested repository. */
export function rootOf(from) {
  for (let dir = path.resolve(from); ; dir = path.dirname(dir)) {
    if (existsSync(path.join(dir, '.git'))) return dir;
    if (path.dirname(dir) === dir) return null;
  }
}

/** The checkout that stays: of a linked worktree the main one it belongs to, else [root] itself. */
export function mainCheckout(root) {
  const link = path.join(root, '.git');
  if (!statSync(link, { throwIfNoEntry: false })?.isFile()) return root;
  const at = /^gitdir:\s*(.+?)\s*$/m.exec(readFileSync(link, 'utf8'))?.[1];
  const main = at && /^(.+)[\\/]\.git[\\/]worktrees[\\/][^\\/]+$/.exec(path.resolve(root, at))?.[1];
  return main || root;
}

/** The registered repository [from] is in, or null for any other. */
export function guestAt(from) {
  const root = rootOf(from);
  if (root === null) return null;
  const repo = LIST.guests.find((g) => g.markers.every((m) => existsSync(path.join(root, m))));
  return repo === undefined ? null : { repo, root };
}

/** `/d/x`, as Git Bash writes it, is D:/x to everything else. */
export function nativePath(p) {
  return process.platform === 'win32' ? p.replace(/^\/([a-zA-Z])(?=\/|$)/, '$1:') : p;
}

/** Whether a word has something in it only the shell knows. */
export const shellOnly = (word) => /[$`*?~]/.test(word);

/** The file that says which checkout [words] (cargo or node, and its arguments) is about, or null: not heavy work of
 * any registered repository, wherever it runs. `any`: the repositories whose list has the command. */
export function guestOperand(words) {
  const exe = exeName(words[0]);
  const args = words.slice(1);
  if (args.some((a) => a === '--help' || a === '-h')) return null;
  const guests = LIST.guests ?? [];
  if (exe === 'dart' || exe === 'npm') {
    const verb = exe === 'dart' ? args[0] : args[0] === 'run' && args.length === 2 ? args[1] : null;
    const any = guests.filter((g) => g[exe]?.includes(verb));
    return any.length === 0 ? null : { any, file: exe === 'dart' ? 'pubspec.yaml' : 'package.json' };
  }
  if (exe === 'cargo') {
    const verb = args.find((a) => !a.startsWith('-') && !a.startsWith('+'));
    const any = guests.filter((g) => g.cargo.includes(verb));
    if (any.length === 0) return null;
    const end = args.indexOf('--');
    const own = end < 0 ? args : args.slice(0, end);
    const at = own.findIndex((a) => a === '--manifest-path' || a.startsWith('--manifest-path='));
    if (at < 0) return { any, file: 'Cargo.toml' };
    const file = own[at].includes('=') ? own[at].slice(own[at].indexOf('=') + 1) : own[at + 1];
    // `--manifest-path="a b"` as typed: the quotes are the shell's.
    return file === undefined ? null : { any, file: file.replace(/^['"]|['"]$/g, '') };
  }
  if (exe === 'node' && args.length > 0 && !args[0].startsWith('-')) {
    const name = path.posix.basename(args[0].replace(/\\/g, '/'));
    const any = guests.filter((g) => g.scripts.some((s) => path.posix.basename(s) === name));
    return any.length === 0 ? null : { any, file: args[0] };
  }
  return null;
}

/** The registered repository's checkout [words], run in [cwd], is heavy work of; null for anything else. */
export function guestTarget(words, cwd) {
  const operand = guestOperand(words);
  if (operand === null) return null;
  const file = path.resolve(cwd, nativePath(operand.file));
  const at = guestAt(path.dirname(file));
  if (at === null || !operand.any.includes(at.repo)) return null;
  const exe = exeName(words[0]);
  if (exe === 'npm') return path.dirname(file) === at.root ? at : null;
  if (exe !== 'node') return at;
  return at.repo.scripts.includes(path.relative(at.root, file).replace(/\\/g, '/')) ? at : null;
}
