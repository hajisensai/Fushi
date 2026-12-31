// feedback.mjs 与 decisions.mjs 共用的命令行解析。

import { FEEDBACK_ID_RE } from '../src/feedback.js';

/**
 * argv → { cmd, id, rest, flags }：valued 里的参数吃下一个值，booleans 里的是开关，rest = 第三个起的位置参数。
 * 编号是随机 base64url，可能以 `--` 开头（如 `--6blR8Obq`）：命令之后的第一个位置上，不认识的 `--…`
 * 形状像编号就当编号；其余不认识的 `--…` 报错，不静默当成开关。
 */
export function parseArgv(argv, { valued, booleans }) {
  const takesValue = new Set(valued);
  const known = new Set([...booleans, '--help']);
  const flags = {};
  const pos = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (takesValue.has(a)) {
      if (i + 1 >= argv.length) throw new Error(`${a} 需要一个值`);
      flags[a.slice(2)] = argv[++i];
    } else if (known.has(a)) {
      flags[a.slice(2)] = true;
    } else if (!a.startsWith('--') || (pos.length === 1 && FEEDBACK_ID_RE.test(a))) {
      pos.push(a);
    } else {
      throw new Error(`不认识的参数：${a}`);
    }
  }
  return { cmd: pos[0] ?? 'help', id: pos[1] ?? null, rest: pos.slice(2), flags };
}
