/**
 * 把 Dart 源码里构成字符串的表达式还原成运行时的字符串值，供 JS 守卫只看「注入 WebView 的那段文本」，
 * 不看 Dart 代码本身。
 *
 * Dart 里内嵌的 JS 都写在字符串表达式里：要判断一段注入脚本有没有按标签名自判 ruby、有没有不带
 * 过滤的 TreeWalker，判据必须作用在表达式的**值**上，而不是在整份 Dart 源码里找特征——后者既会
 * 把 Dart 侧的 package:html 调用、CSS 字面量、按键名 `'RB'` 当成 JS（误报），又得靠一张「DOM
 * 访问写法」特征表决定哪些文件要查（漏网）。
 *
 * 这里做一个够用的 Dart 词法 + 常量折叠：
 * - 词法：跳过行注释与可嵌套的块注释；认 `'` / `"` / `'''` / `"""` 与 `r` 前缀的原始字符串；非原始
 *   字符串按 Dart 规则反转义（`\'` → `'`、`\n` → 换行、`\xHH`、`\uHHHH`、`\u{H…}`，其余 `\c` → `c`）；
 *   相邻字面量（中间只隔空白 / 注释）按 Dart 语义拼成一段。
 * - 折叠：插值 `${…}` / `$name` 与 `+` 拼接按常量折叠回值——插值里是字符串表达式（`${'RT'}`、
 *   `${a + 'b'}`）就代入它的值；名字（`$kRubySel`、`${Sel.rt}`、`${p.kSel}`）追到定义：同库（本文件 +
 *   part）里任何以字符串表达式初始化 / 赋值的名字，以及 import / export 链上 fushi/lib 内库的顶层与
 *   类成员。一个名字有几个候选值就展开成几段（宁多不漏）。
 * - 折叠不了的：插值里的运行期值（参数、方法调用结果）是数据，换成占位符 `_`；`+` / `+=` 拼接里有
 *   折叠不了的操作数（运行期值、调用、成员访问、追不到定义的名字）则记进 `unfoldable`——守卫在作用
 *   域内直接判红（要拼运行期值就写插值）。
 */

const IDENT_START = /[A-Za-z_$]/;
const IDENT_CHAR = /[A-Za-z0-9_$]/;
const SIMPLE_ESCAPES = { n: "\n", r: "\r", t: "\t", b: "\b", f: "\f", v: "\v" };
const PUNCT = [
  ">>>=", "...", "<<=", ">>=", "??=", "~/=", ">>>",
  "..", "?.", "??", "=>", "==", "!=", "<=", ">=", "&&", "||", "~/", "++", "--",
  "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<",
];
/** 一个名字最多展开的候选值个数（再多就只取前这么多，免得组合爆炸）。 */
const MAX_VARIANTS = 32;
/** 运行期值 / 折叠不了的插值的占位符。 */
export const PLACEHOLDER = "_";

/**
 * 词法：`src` 切成 token。字符串 token 的 `parts` 是 `{ text }` / `{ expr: token[] }` / `{ name }`。
 * 相邻字符串字面量已合并成一个 `str` token。
 */
export function tokenizeDart(src) {
  const n = src.length;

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

  function skipSpaceAndComments(at) {
    let k = at;
    for (;;) {
      while (k < n && /\s/.test(src[k])) k++;
      const after = skipComment(k);
      if (after < 0) return k;
      k = after;
    }
  }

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

  /** 读一个字面量，返回 `{ parts, end }`。 */
  function readLiteral(lit) {
    let k = lit.bodyStart;
    const parts = [];
    let text = "";
    const flush = () => {
      if (text !== "") parts.push({ text });
      text = "";
    };
    while (k < n) {
      if (src.startsWith(lit.quote, k)) {
        flush();
        return { parts, end: k + lit.quote.length };
      }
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
          flush();
          const inner = scan(k + 2, true);
          parts.push({ expr: inner.tokens, source: src.slice(k + 2, inner.end - 1) });
          k = inner.end;
          continue;
        }
        if (/[A-Za-z_]/.test(src[k + 1] ?? "")) {
          flush();
          let e = k + 1;
          while (e < n && /[A-Za-z0-9_]/.test(src[e])) e++;
          parts.push({ name: src.slice(k + 1, e) });
          k = e;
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

  /** 从 `at` 扫 token；`inInterpolation` 时扫到配对的 `}` 为止。 */
  function scan(at, inInterpolation) {
    const tokens = [];
    let depth = 0;
    let k = at;
    while (k < n) {
      const after = skipComment(k);
      if (after >= 0) {
        k = after;
        continue;
      }
      const c = src[k];
      if (/\s/.test(c)) {
        k++;
        continue;
      }
      const lit = literalStart(k);
      if (lit !== null) {
        const start = k;
        let { parts, end } = readLiteral(lit);
        // 相邻字面量按 Dart 语义拼成一段。
        for (;;) {
          const next = literalStart(skipSpaceAndComments(end));
          if (next === null) break;
          const more = readLiteral(next);
          parts = parts.concat(more.parts);
          end = more.end;
        }
        tokens.push({ type: "str", parts, start, end });
        k = end;
        continue;
      }
      if (IDENT_START.test(c)) {
        let e = k + 1;
        while (e < n && IDENT_CHAR.test(src[e])) e++;
        tokens.push({ type: "id", value: src.slice(k, e), start: k, end: e });
        k = e;
        continue;
      }
      if (/[0-9]/.test(c)) {
        let e = k + 1;
        while (e < n && /[0-9A-Za-z_.]/.test(src[e]) && !(src[e] === "." && !/[0-9]/.test(src[e + 1] ?? ""))) e++;
        tokens.push({ type: "num", value: src.slice(k, e), start: k, end: e });
        k = e;
        continue;
      }
      if (inInterpolation) {
        if (c === "{") depth++;
        else if (c === "}") {
          if (depth === 0) return { tokens, end: k + 1 };
          depth--;
        }
      }
      const op = PUNCT.find((p) => src.startsWith(p, k)) ?? c;
      tokens.push({ type: "punct", value: op, start: k, end: k + op.length });
      k += op.length;
    }
    if (inInterpolation) throw new Error(`unterminated interpolation at offset ${at}`);
    return { tokens, end: k };
  }

  return scan(0, false).tokens;
}

const isPunct = (t, v) => t !== undefined && t.type === "punct" && t.value === v;
const isStr = (t) => t !== undefined && t.type === "str";
const isId = (t) => t !== undefined && t.type === "id";

/** 候选值列表的笛卡尔拼接（封顶 [MAX_VARIANTS]）。 */
function concatCandidates(left, right) {
  const out = [];
  for (const a of left) {
    for (const b of right) {
      out.push(a + b);
      if (out.length >= MAX_VARIANTS) return out;
    }
  }
  return out;
}

/**
 * 求值器：`resolve(qualifiedName)` 返回一个名字的候选值（字符串数组；追不到返回空数组）。
 */
function evaluator(resolve) {
  /** 字符串 token 的候选值；插值里折叠不了的换成 [PLACEHOLDER]。 */
  function strValues(tok) {
    let acc = [""];
    for (const part of tok.parts) {
      let values;
      if (part.text !== undefined) values = [part.text];
      else if (part.name !== undefined) values = resolve(part.name);
      else {
        const whole = chainAt(part.expr, 0);
        values = whole !== null && whole.end === part.expr.length && whole.foldable ? whole.values : [];
      }
      acc = concatCandidates(acc, values.length > 0 ? values : [PLACEHOLDER]);
    }
    return acc;
  }

  /**
   * `tokens[i]` 起的一个操作数：字符串、（带前缀的）名字、括号里的字符串表达式。
   * 返回 `{ values, foldable, end, str }`（`str`：操作数是一个字符串、后面没接成员访问 / 调用）；
   * 不是操作数时 null。
   */
  function operandAt(tokens, i) {
    const t = tokens[i];
    if (isStr(t)) return finishOperand(tokens, { values: strValues(t), foldable: true, end: i + 1, str: true });
    if (isId(t)) {
      let end = i + 1;
      let name = t.value;
      while (isPunct(tokens[end], ".") && isId(tokens[end + 1])) {
        name += `.${tokens[end + 1].value}`;
        end += 2;
      }
      const values = resolve(name);
      return finishOperand(tokens, { values: values.length > 0 ? values : [PLACEHOLDER], foldable: values.length > 0, end });
    }
    if (isPunct(t, "(")) {
      const close = matchForward(tokens, i);
      const inner = tokens.slice(i + 1, close);
      const whole = chainAt(inner, 0);
      const ok = whole !== null && whole.end === inner.length && whole.foldable;
      return finishOperand(tokens, { values: ok ? whole.values : [PLACEHOLDER], foldable: ok, end: close + 1 });
    }
    return null;
  }

  /** 操作数后面接着调用 / 下标 / 成员访问 / 更高优先级运算时，它就不是可折叠的值了。 */
  function finishOperand(tokens, op) {
    const next = tokens[op.end];
    if (next !== undefined && next.type === "punct" && ["(", "[", ".", "?.", "!", "*", "/", "%", "~/", ".."].includes(next.value)) {
      let end = op.end;
      // 吃掉后缀链，免得调用实参里的东西被当成外层拼接的操作数。
      while (tokens[end] !== undefined && tokens[end].type === "punct" && ["(", "[", ".", "?.", "!"].includes(tokens[end].value)) {
        if (tokens[end].value === "(" || tokens[end].value === "[") end = matchForward(tokens, end) + 1;
        else end += isId(tokens[end + 1]) ? 2 : 1;
      }
      return { values: [PLACEHOLDER], foldable: false, end: Math.max(end, op.end + 1) };
    }
    return op;
  }

  /** `tokens[i]` 起的 `operand (+ operand)*`；第一个 token 不是操作数时 null。 */
  function chainAt(tokens, i) {
    const first = operandAt(tokens, i);
    if (first === null) return null;
    let { values, foldable, end } = first;
    let operands = 1;
    let hasStr = first.str === true;
    while (isPunct(tokens[end], "+")) {
      const next = operandAt(tokens, end + 1);
      if (next === null) {
        foldable = false;
        end += 1;
        break;
      }
      hasStr = hasStr || next.str === true;
      values = concatCandidates(values, next.values);
      foldable = foldable && next.foldable;
      end = next.end;
      operands++;
    }
    return { values, foldable, end, operands, hasStr };
  }

  return { strValues, chainAt };
}

/** `tokens[open]` 是 `(` / `[` / `{` 时，与它配对的收尾 token 下标（没有就是末尾）。 */
function matchForward(tokens, open) {
  const pairs = { "(": ")", "[": "]", "{": "}" };
  const o = tokens[open].value;
  const c = pairs[o];
  let depth = 0;
  for (let k = open; k < tokens.length; k++) {
    if (isPunct(tokens[k], o)) depth++;
    else if (isPunct(tokens[k], c) && --depth === 0) return k;
  }
  return tokens.length;
}

/** 拼接链左边界前不能是这些（它们把左边的东西绑成了更大的表达式）。 */
const BINDS_LEFT = new Set([".", "?.", "!", "*", "/", "%", "~/", "-", ".."]);

/**
 * `src` 里每段字符串表达式的运行时值（相邻字面量、插值、`+` 拼接都已折叠），以及折叠不了的拼接。
 * @param {string} src
 * @param {(name: string) => string[]} [resolve] 名字 → 候选值；默认只认本文件里的定义。
 * @returns {{ literals: string[], unfoldable: string[] }}
 */
export function dartStringExpressions(src, resolve, tokens = tokenizeDart(src)) {
  const lookup = resolve ?? fileResolver(tokens);
  const { strValues, chainAt } = evaluator(lookup);
  const literals = [];
  const unfoldable = [];

  function emit(list) {
    let i = 0;
    while (i < list.length) {
      const t = list[i];
      // 先把插值里的字符串表达式按同一套规则过一遍（插值里的字面量另算一段）。
      if (isStr(t)) for (const part of t.parts) if (part.expr !== undefined) emit(part.expr);
      const chain = isStr(t) || isId(t) || isPunct(t, "(") ? chainAt(list, i) : null;
      if (chain === null || (!chain.hasStr && !isStr(t))) {
        i++;
        continue;
      }
      if (chain.operands > 1 && chain.hasStr) {
        const prev = list[i - 1];
        const boundLeft = prev !== undefined && prev.type === "punct" && (BINDS_LEFT.has(prev.value) || prev.value === "+=");
        if (!chain.foldable || boundLeft) unfoldable.push(src.slice(list[i].start, list[chain.end - 1].end));
        // 拼接链里的插值、括号 / 调用实参里的子表达式同样要扫。
        for (let k = i + 1; k < chain.end; k++) {
          if (isStr(list[k])) for (const part of list[k].parts) if (part.expr !== undefined) emit(part.expr);
          if (isPunct(list[k], "(") || isPunct(list[k], "[")) {
            const close = matchForward(list, k);
            emit(list.slice(k + 1, close));
            k = close;
          }
        }
        literals.push(...chain.values);
        i = chain.end;
        continue;
      }
      if (isStr(t)) {
        const prev = list[i - 1];
        // `x + 'lit'`（左操作数是运行期值）/ `s += 'lit'`：拼接左侧折叠不了（`n + 'lit'.length` 不是拼接）。
        if (chain.hasStr && prev !== undefined && prev.type === "punct" && (prev.value === "+" || prev.value === "+=")) {
          unfoldable.push(src.slice((list[i - 2] ?? prev).start, t.end));
        }
        literals.push(...strValues(t));
      }
      i = isStr(t) ? i + 1 : chain.end;
    }
  }

  emit(tokens);
  return { literals, unfoldable };
}

/** 兼容入口：只要值（单文件解析）。 */
export function dartStringLiterals(src, resolve) {
  return dartStringExpressions(src, resolve).literals;
}

/**
 * 一组 token 里「名字 = 字符串表达式」的定义：`[{ name, depth, start, valueTokens }]`。
 * 声明（const / final / var / 带类型）、赋值、默认参数都算；`depth` 是所在的花括号深度
 * （0 = 顶层，1 = 类 / mixin / 扩展成员）。
 */
export function stringDefinitions(tokens) {
  const defs = [];
  let depth = 0;
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (isPunct(t, "{")) depth++;
    else if (isPunct(t, "}")) depth--;
    if (!isId(t) || !isPunct(tokens[i + 1], "=")) continue;
    if (isPunct(tokens[i - 1], ".")) continue; // `obj.field = …` 不是这个名字的定义
    // 值一直到 `;` / `,` / 配对外的 `)` `}`。
    let end = i + 2;
    let nest = 0;
    for (; end < tokens.length; end++) {
      const v = tokens[end];
      if (v.type !== "punct") continue;
      if (["(", "[", "{"].includes(v.value)) nest++;
      else if ([")", "]", "}"].includes(v.value)) {
        if (nest === 0) break;
        nest--;
      } else if (nest === 0 && (v.value === ";" || v.value === ",")) break;
    }
    const valueTokens = tokens.slice(i + 2, end);
    if (valueTokens.some(isStr)) defs.push({ name: t.value, depth, valueTokens });
  }
  return defs;
}

/** 只看本文件定义的解析器（单文件用例、没有库上下文时）。 */
export function fileResolver(tokens) {
  const byName = groupByName(stringDefinitions(tokens));
  let resolve = null;
  resolve = definitionResolver(
    (prefix, name) => (prefix === null || isClassName(prefix) ? (byName.get(name) ?? []) : []),
    () => resolve,
  );
  return resolve;
}

const isClassName = (segment) => /^_?[A-Z]/.test(segment);

function groupByName(defs) {
  const map = new Map();
  for (const d of defs) {
    if (!map.has(d.name)) map.set(d.name, []);
    map.get(d.name).push(d);
  }
  return map;
}

/**
 * 解析器：`lookup(prefix, name)` 给出候选定义（带前缀的名字只认 import 前缀与类名——`obj.field`
 * 是运行期值），定义的值用 `resolverOf(def)`（定义所在库的解析器）求，名字之间的环按追不到算。
 */
function definitionResolver(lookup, resolverOf) {
  const memo = new Map();
  const visiting = new Set();
  return function resolve(qualified) {
    if (memo.has(qualified)) return memo.get(qualified);
    if (visiting.has(qualified)) return [];
    visiting.add(qualified);
    const segments = qualified.split(".");
    const name = segments[segments.length - 1];
    const prefix = segments.length > 1 ? segments[0] : null;
    const out = new Set();
    for (const d of lookup(prefix, name)) {
      const { chainAt } = evaluator(resolverOf(d));
      const whole = chainAt(d.valueTokens, 0);
      if (whole !== null && whole.end === d.valueTokens.length && whole.foldable) {
        for (const v of whole.values) if (out.size < MAX_VARIANTS) out.add(v);
      }
    }
    visiting.delete(qualified);
    const result = [...out];
    memo.set(qualified, result);
    return result;
  };
}

/** `import` / `export` / `part` / `part of` 指令：`[{ kind, uri, prefix }]`。 */
function directives(tokens) {
  const out = [];
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (!isId(t) || !["import", "export", "part"].includes(t.value)) continue;
    if (i > 0 && !isPunct(tokens[i - 1], ";")) continue;
    let kind = t.value;
    let k = i + 1;
    if (kind === "part" && isId(tokens[k]) && tokens[k].value === "of") {
      kind = "part of";
      k++;
    }
    const uriTok = tokens[k];
    if (!isStr(uriTok) || uriTok.parts.length !== 1 || uriTok.parts[0].text === undefined) continue;
    let prefix = null;
    for (let j = k + 1; j < tokens.length && !isPunct(tokens[j], ";"); j++) {
      if (isId(tokens[j]) && tokens[j].value === "as" && isId(tokens[j + 1])) prefix = tokens[j + 1].value;
    }
    out.push({ kind, uri: uriTok.parts[0].text, prefix });
  }
  return out;
}

/** 按 key 缓存一次计算。 */
function cached(map, key, compute) {
  if (!map.has(key)) map.set(key, compute());
  return map.get(key);
}

/**
 * 一个包 `lib/` 目录的库索引：按库（主文件 + part）建定义表、跟 import / export 链解析名字。
 * `files` 是 `lib/` 下全部 Dart 文件的相对路径（`/` 分隔），`read(path)` 读源码，`packageName`
 * 是 `package:<名>/` 的名字。同库（本文件 + part）任何深度的定义都算；import 来的库只取顶层与
 * 类成员（花括号深度 ≤ 1），并跟它的 export 链。
 */
export class DartLibraryIndex {
  constructor(files, read, packageName) {
    this.files = new Set(files);
    this.read = read;
    this.packageName = packageName;
    this.caches = {};
  }

  cache(kind, key, compute) {
    return cached((this.caches[kind] ??= new Map()), key, compute);
  }

  tokens(path) {
    return this.cache("tokens", path, () => tokenizeDart(this.read(path)));
  }

  directivesOf(path) {
    return this.cache("directives", path, () => directives(this.tokens(path)));
  }

  /** `from` 里写的 uri 指向 lib/ 下的哪个文件（不在本包 lib/ 里返回 null）。 */
  resolveUri(from, uri) {
    let target;
    const pkg = `package:${this.packageName}/`;
    if (uri.startsWith(pkg)) target = uri.slice(pkg.length);
    else if (/^[a-z]+:/.test(uri)) return null;
    else {
      const parts = from.split("/").slice(0, -1);
      for (const seg of uri.split("/")) {
        if (seg === "..") parts.pop();
        else if (seg !== ".") parts.push(seg);
      }
      target = parts.join("/");
    }
    return this.files.has(target) ? target : null;
  }

  /** 文件所在库的主文件。 */
  libraryOf(path) {
    return this.cache("library", path, () => {
      const partOf = this.directivesOf(path).find((d) => d.kind === "part of");
      return partOf === undefined ? path : (this.resolveUri(path, partOf.uri) ?? path);
    });
  }

  /** 库的全部文件（主文件 + part）。 */
  unitsOf(library) {
    return this.cache("units", library, () => [
      library,
      ...this.directivesOf(library)
        .filter((d) => d.kind === "part")
        .map((d) => this.resolveUri(library, d.uri))
        .filter((p) => p !== null),
    ]);
  }

  /** 库自己（主文件 + part）的全部定义，带上所在库。 */
  ownDefs(library) {
    return this.cache("own", library, () =>
      this.unitsOf(library).flatMap((u) => stringDefinitions(this.tokens(u)).map((d) => ({ ...d, library }))),
    );
  }

  /** 库对外可见的定义（顶层与类成员；跟 export 链），按名字分组。 */
  publicDefs(library) {
    return this.cache("public", library, () => {
      const seen = new Set();
      const out = [];
      const visit = (lib) => {
        if (seen.has(lib)) return;
        seen.add(lib);
        out.push(...this.ownDefs(lib).filter((d) => d.depth <= 1));
        for (const d of this.directivesOf(lib)) {
          if (d.kind !== "export") continue;
          const target = this.resolveUri(lib, d.uri);
          if (target !== null) visit(target);
        }
      };
      visit(library);
      return groupByName(out);
    });
  }

  /** 库里名字的可见定义：同库任何深度 + 按前缀 import 来的库的公开定义。 */
  visibleDefs(library, prefix) {
    return this.cache(`visible:${prefix ?? ""}`, library, () => {
      const merged = new Map();
      const add = (byName) => {
        for (const [name, defs] of byName) {
          if (!merged.has(name)) merged.set(name, []);
          merged.get(name).push(...defs);
        }
      };
      if (prefix === null) add(groupByName(this.ownDefs(library)));
      for (const d of this.directivesOf(library)) {
        if (d.kind !== "import" || d.prefix !== prefix) continue;
        const target = this.resolveUri(library, d.uri);
        if (target !== null) add(this.publicDefs(target));
      }
      return merged;
    });
  }

  /** 库的解析器（库内共用一份备忘）。 */
  resolverOfLibrary(library) {
    return this.cache("resolver", library, () =>
      definitionResolver(
        (prefix, name) => {
          const defs = [];
          if (prefix === null || isClassName(prefix)) defs.push(...(this.visibleDefs(library, null).get(name) ?? []));
          if (prefix !== null) defs.push(...(this.visibleDefs(library, prefix).get(name) ?? []));
          return defs;
        },
        (def) => this.resolverOfLibrary(def.library),
      ),
    );
  }

  /** `path` 里每段字符串表达式的值与折叠不了的拼接（名字按库上下文解析）。 */
  expressionsOf(path) {
    return dartStringExpressions(this.read(path), this.resolverOfLibrary(this.libraryOf(path)), this.tokens(path));
  }
}
