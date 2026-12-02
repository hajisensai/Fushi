/**
 * 把 Dart 源码里的字符串字面量还原成运行时的字符串值，供 JS 守卫只看「注入 WebView 的那段文本」，
 * 不看 Dart 代码本身。
 *
 * Dart 里内嵌的 JS 都写在字符串字面量里：要判断一段注入脚本有没有按标签名自判 ruby、有没有不带
 * 过滤的 TreeWalker，判据必须作用在字面量的**值**上，而不是在整份 Dart 源码里找特征——后者既会
 * 把 Dart 侧的 package:html 调用、CSS 字面量、按键名 `'RB'` 当成 JS（误报），又得靠一张「DOM
 * 访问写法」特征表决定哪些文件要查（漏网：表里没有的写法 `n.matches('rt, rp')` 就整份不查）。
 *
 * 这里做一个够用的 Dart 词法：跳过行注释与可嵌套的块注释；认 `'` / `"` / `'''` / `"""` 与 `r`
 * 前缀的原始字符串；非原始字符串按 Dart 规则反转义（`\'` → `'`、`\n` → 换行、`\xHH`、`\uHHHH`、
 * `\u{H…}`，其余 `\c` → `c`）；`$name` / `${…}` 插值换成占位符 `_`（插值表达式里的字面量另算一
 * 段）；相邻字面量（中间只隔空白 / 注释）按 Dart 语义拼成一段——注入脚本常被拆成多行相邻字面量，
 * 判据跨在拆分边界上也照样看得见。
 */

const IDENT_CHAR = /[A-Za-z0-9_$]/;
const IDENT_START = /[A-Za-z_]/;
const SIMPLE_ESCAPES = { n: "\n", r: "\r", t: "\t", b: "\b", f: "\f", v: "\v" };

/**
 * Dart 源码里每一段字符串字面量（相邻字面量已拼接）的运行时值，按出现顺序。
 * @param {string} src
 * @returns {string[]}
 */
export function dartStringLiterals(src) {
  const n = src.length;
  const chunks = [];

  /** `at` 处是注释时返回注释之后的下标，否则 -1。块注释可嵌套。 */
  function skipComment(at) {
    if (src[at] !== "/") return -1;
    if (src[at + 1] === "/") {
      const end = src.indexOf("\n", at);
      return end < 0 ? n : end;
    }
    if (src[at + 1] === "*") {
      let depth = 1;
      let k = at + 2;
      while (k < n && depth > 0) {
        if (src[k] === "/" && src[k + 1] === "*") {
          depth++;
          k += 2;
        } else if (src[k] === "*" && src[k + 1] === "/") {
          depth--;
          k += 2;
        } else {
          k++;
        }
      }
      return k;
    }
    return -1;
  }

  /** `at` 处开始一个字符串字面量时返回它的形态，否则 null。 */
  function literalStart(at) {
    let k = at;
    let raw = false;
    if (src[k] === "r" && (src[k + 1] === "'" || src[k + 1] === '"') && !IDENT_CHAR.test(src[k - 1] ?? "")) {
      raw = true;
      k++;
    }
    const q = src[k];
    if (q !== "'" && q !== '"') return null;
    const quote = src[k + 1] === q && src[k + 2] === q ? q.repeat(3) : q;
    return { raw, quote, bodyStart: k + quote.length };
  }

  /** 读一个字面量的值，返回 `{ text, end }`（end 是收尾引号之后）。 */
  function readLiteral(lit) {
    let k = lit.bodyStart;
    let text = "";
    while (k < n) {
      if (src.startsWith(lit.quote, k)) return { text, end: k + lit.quote.length };
      const c = src[k];
      if (!lit.raw && c === "\\") {
        const d = src[k + 1] ?? "";
        if (d in SIMPLE_ESCAPES) {
          text += SIMPLE_ESCAPES[d];
          k += 2;
        } else if (d === "x") {
          text += String.fromCharCode(parseInt(src.slice(k + 2, k + 4), 16));
          k += 4;
        } else if (d === "u" && src[k + 2] === "{") {
          const close = src.indexOf("}", k + 3);
          text += String.fromCodePoint(parseInt(src.slice(k + 3, close), 16));
          k = close + 1;
        } else if (d === "u") {
          text += String.fromCharCode(parseInt(src.slice(k + 2, k + 6), 16));
          k += 6;
        } else {
          text += d;
          k += 2;
        }
        continue;
      }
      if (!lit.raw && c === "$") {
        if (src[k + 1] === "{") {
          k = scanCode(k + 2, true);
          text += "_";
          continue;
        }
        if (IDENT_START.test(src[k + 1] ?? "")) {
          k++;
          while (k < n && /[A-Za-z0-9_]/.test(src[k])) k++;
          text += "_";
          continue;
        }
      }
      text += c;
      k++;
    }
    // 字面量读到文件尾还没收尾：词法与源码不符（或源码本身坏了），后面的判据看的是错切的文本，
    // 不能当成「没有违规」静默放过。
    throw new Error(`unterminated string literal at offset ${lit.bodyStart}`);
  }

  /** 从 `at` 读一串相邻字面量并拼成一段，返回之后的下标。 */
  function readAdjacent(first) {
    let { text, end } = readLiteral(first);
    for (;;) {
      let k = end;
      for (;;) {
        while (k < n && /\s/.test(src[k])) k++;
        const after = skipComment(k);
        if (after < 0) break;
        k = after;
      }
      const next = literalStart(k);
      if (next === null) break;
      const more = readLiteral(next);
      text += more.text;
      end = more.end;
    }
    chunks.push(text);
    return end;
  }

  /** 扫代码；`inInterpolation` 时扫到配对的 `}` 为止并返回其后下标。 */
  function scanCode(at, inInterpolation) {
    let depth = 0;
    let k = at;
    while (k < n) {
      const after = skipComment(k);
      if (after >= 0) {
        k = after;
        continue;
      }
      const lit = literalStart(k);
      if (lit !== null) {
        k = readAdjacent(lit);
        continue;
      }
      if (inInterpolation) {
        if (src[k] === "{") depth++;
        else if (src[k] === "}") {
          if (depth === 0) return k + 1;
          depth--;
        }
      }
      k++;
    }
    return k;
  }

  scanCode(0, false);
  return chunks;
}
