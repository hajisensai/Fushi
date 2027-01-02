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
/** Variables bash itself reads or keeps changing: the assignment does something, or the value does not stay. */
const OF_THE_SHELL = new RegExp('^(?:BASH\\w*|IFS|PS\\d|LC_\\w+|LANG|SECONDS|S?RANDOM|EPOCH\\w+|LINENO|OPT\\w+|HIST\\w+|' +
  'TIMEFORMAT|TMOUT|PATH|HOME|CDPATH|PWD|OLDPWD|GLOBIGNORE|EXECIGNORE|FIGNORE|FUNCNEST|POSIXLY_CORRECT|DIRSTACK|' +
  'PIPESTATUS|UID|EUID|PPID|GROUPS|HOSTNAME|SHELLOPTS|REPLY|COLUMNS|LINES)$');
/** Text from elsewhere that runs in this shell and may read any variable. */
const RUNS_UNSEEN = /(?:^|[;&|({!\n]|\b(?:then|do|else|if|while|until|builtin|command)\s)\s*(?:\.|source|eval)\s/;
/** Quoted text, escapes and comments in the order the shell meets them: `"it's"` opens no single quote. */
const QUOTED = /\\.|"(?:\\.|[^"\\])*"|\$'(?:\\.|[^'\\])*'|'[^']*'|(?<![^\s;&|(])#[^\n]*/gs;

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
    if (values.has(name) || !SAFE_VALUE.test(value) || exported.has(name.toUpperCase()) || OF_THE_SHELL.test(name)) return command;
    values.set(name, value);
    rest = rest.slice(m[0].length);
  }
  if (values.size === 0 || !rest.trim() || RUNS_UNSEEN.test(rest)) return command;
  for (const [name, value] of values) {
    const uses = new RegExp(String.raw`\$(?:\{${name}\}|${name}(?!\w))`, 'g');
    const used = (/** @type {string} */ text) => text.search(uses) >= 0;
    // No path shorthand: whoever reads it is not in the text.
    if (!used(rest)) return command;
    // Assigned again, or read by a child: any mention without a `$` counts, which is never wrong.
    if (new RegExp(String.raw`(?<![\w$\{])${name}(?![\w}])`).test(rest)) return command;
    // `${J%/}`, `${#J}`, `${!J}` need the variable; `\$J` is no use of it.
    if (new RegExp(String.raw`\$\{[#!]?${name}(?![\w}])|\$\{[#!]${name}\}|\\\$\{?${name}(?!\w)`).test(rest)) return command;
    // Literal there: single quotes, paired in the shell's order or (inside `"$(...)"`) simply as they come.
    const literal = (rest.match(QUOTED) ?? []).filter((q) => /^\$?'/.test(q));
    if ([...literal, ...(rest.match(/'[^']*'/g) ?? [])].some(used)) return command;
    // And the body of a heredoc with a quoted delimiter. An apostrophe in any body upsets the pairs behind it.
    const heredoc = rest.search(/<<-?\s*[^\s;&|<>()]*['"\\]|<<[^']*'/);
    if (heredoc >= 0 && used(rest.slice(heredoc))) return command;
    // `$a$J`: a value that goes on like a name would lengthen the one before it (`$aold`), and `$$J` is the PID and a J.
    if (new RegExp(String.raw`\$${/^\w/.test(value) ? String.raw`\w*` : ''}${uses.source}`).test(rest)) return command;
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
