// A step of command_hook.mjs (Bash): rewrite the two command shapes that worktree isolation rejects most.
//
// Claude Code lets a Bash call run in a worktree session only when it can prove from the text that every path stays
// inside. Two habits defeat that proof although the command is harmless (2026-10-29: 3184 rejections in two weeks):
//
//  1. a leading `cd <dir> &&` / `cd <dir>;` to where the session already is: dropped, it changes nothing;
//  2. leading plain assignments used as path shorthand (`J=C:/x; python $J/a.py`): they are not exported, so putting in
//     their literal values is equivalent.
//
// Anything not provably equivalent is left as it is; Claude Code then judges it as before.

const SEP = String.raw`\s*(?:&&|;)\s*`;
const CD = new RegExp(String.raw`^\s*cd\s+(?:"([^"]+)"|'([^']+)'|([^\s;&|"']+))${SEP}`);
const ASSIGN = new RegExp(String.raw`^\s*([A-Za-z_]\w*)=(?:"([^"$\`\\]*)"|'([^']*)'|([^\s;&|"'$\`\\]+))${SEP}`);
/** Values that may stand unquoted wherever a $VAR can: no spaces, globs or characters of the shell. */
const SAFE_VALUE = /^[A-Za-z0-9_./:@+,=-]+$/;

/** Comparable form of a Windows / Git Bash path: forward slashes, drive letter, no case. @param {string} p */
const normal = (p) =>
  p.trim().replaceAll('\\', '/').replace(/^\/([a-zA-Z])(?=\/|$)/, '$1:').replace(/\/+$/, '').toLowerCase();

/** @param {string} command @param {string} cwd */
function withoutNoopCd(command, cwd) {
  const m = CD.exec(command);
  return m !== null && normal(m[1] ?? m[2] ?? m[3]) === normal(cwd) ? command.slice(m[0].length) : command;
}

/** @param {string} command @param {Set<string>} exported Upper-case names of the variables the shell inherits. */
function withValues(command, exported) {
  let rest = command;
  /** @type {Map<string, string>} */
  const values = new Map();
  for (let m = ASSIGN.exec(rest); m !== null; m = ASSIGN.exec(rest)) {
    const name = m[1];
    const value = m[2] ?? m[3] ?? m[4];
    // One the shell inherited (PATH, TMP) stays exported: what the command starts reads the new value.
    if (values.has(name) || !SAFE_VALUE.test(value) || exported.has(name.toUpperCase())) return command;
    values.set(name, value);
    rest = rest.slice(m[0].length);
  }
  if (values.size === 0 || !rest.trim()) return command;
  for (const [name, value] of values) {
    const uses = new RegExp(String.raw`\$(?:\{${name}\}|${name}(?!\w))`, 'g');
    const used = (/** @type {string} */ text) => text.search(uses) >= 0;
    // Assigned again, or read by a child: any mention without a `$` counts, which is never wrong.
    if (new RegExp(String.raw`(?<![\w$\{])${name}(?![\w}])`).test(rest)) return command;
    // `${J%/}`, `${#J}`, `${!J}` need the variable; `\$J` is no use of it.
    if (new RegExp(String.raw`\$\{[#!]?${name}(?![\w}])|\$\{[#!]${name}\}|\\\$\{?${name}(?!\w)`).test(rest)) return command;
    // Literal there: single quotes, the body of a heredoc with a quoted delimiter.
    if ((rest.match(/'[^']*'/g) ?? []).some(used)) return command;
    const heredoc = rest.search(/<<-?\s*['"\\]/);
    if (heredoc >= 0 && used(rest.slice(heredoc))) return command;
    rest = rest.replace(uses, () => value);
  }
  return rest;
}

/**
 * The equivalent command the static check can verify, or [command] itself.
 * @param {string} command @param {string} cwd
 * @param {Record<string, string | undefined>} [env] What the shell inherits.
 * @returns {string}
 */
export function staticPathCommand(command, cwd, env = {}) {
  const exported = new Set(Object.keys(env).map((name) => name.toUpperCase()));
  for (let current = command; ;) {
    const next = withValues(withoutNoopCd(current, cwd), exported);
    if (next === current) return current;
    current = next;
  }
}

/**
 * The tool input to run instead, or null when the call is left as it is.
 * @param {any} payload PreToolUse hook input. @param {Record<string, string | undefined>} [env]
 * @returns {Record<string, unknown> | null}
 */
export function staticPathToolInput(payload, env) {
  const command = payload?.tool_input?.command;
  if (payload?.tool_name !== 'Bash' || typeof command !== 'string') return null;
  const next = staticPathCommand(command, typeof payload.cwd === 'string' && payload.cwd ? payload.cwd : process.cwd(), env);
  return next === command ? null : { ...payload.tool_input, command: next };
}
