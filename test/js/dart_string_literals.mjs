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
 * - 折叠：插值 `${…}` / `$name`、`+` 拼接、条件表达式 `?:` / `??` 与 `switch` 表达式（各分支都是候选
 *   值）、列表字面量的 `join`、字符串方法（`replaceAll` / `replaceFirst` / 大小写 / `trim` / `toString` /
 *   `substring` / `padLeft` …，接收者是字面量或可追名字）、取元素（`[…].first`、`kTags[0]`、
 *   `kMap['k']`）、同一个 `StringBuffer` 的构造器初始内容与几次 `write` / `writeln` / `writeAll`（按
 *   源码顺序拼成一段，`writeAll` 的实参可以是已知列表名）都按常量折叠回值；认不出的成员（扩展方法）
 *   取「接收者的值或运行期值」两种候选。名字（`$kRubySel`、
 *   `${Sel.rt}`、`${p.kSel}`、getter `${G.rt}`、函数 `${sel()}`、已知列表的下标 `${kTags[0]}`）追到
 *   定义：同库（本文件 + part）任何深度的 `name = 值`、`get name => 值`、`name(…) => 值` /
 *   `{ return 值; }`；import / export 链上的库（fushi/lib 以及传进来的别的包，`@<包名>/…`）只取顶层，
 *   类成员要写 `Class.name` 才追。一个名字有几个候选值就展开成几段（宁多不漏）。候选超出预算
 *   （[MAX_VARIANTS] / [MAX_CHARS]）时不截断：留一组窗口覆盖集（[WINDOW]），覆盖集也放不下就判红。
 * - 判红只有一条判据，上面每种写法共用：**值位置**（值原样进结果的地方——字符串本身、`+` 的操作数、
 *   条件 / `??` 的分支、被 `join` 的元素与分隔符、`write` 的实参、字符串方法的接收者与实参、
 *   getter / 函数的返回值）上的字符串字面量或可追名字折叠不了，就记进 `unfoldable`，守卫在作用域内
 *   直接判红。不在值位置的字面量（`m['k']` 的键、任意调用的实参）与运行期值（参数、调用结果）只是
 *   数据，在插值、分支、元素、`write` 实参里换成占位符 `_`。`+` / `+=` 从严：有字符串字面量参与、
 *   整体却折叠不了（含运行期操作数）就判红——要拼运行期值写插值。
 * - 已知的边界：控制流里的 `write`（`if (c) b.write('rt')`）照样按源码顺序拼进同一段（只产生「各
 *   分支都执行」这一个候选）；`list.add(…)` 之后再 `join` 的列表只看初始化；接收者是运行期值的
 *   `x.replaceAll('a', 'rt')` 结果是数据。登记在 BUG-5783。
 */

const IDENTIFIER = /[A-Za-z_$][A-Za-z0-9_$]*/y;
const IDENT_CHAR = /[A-Za-z0-9_$]/;
const SIMPLE_ESCAPES = { n: "\n", r: "\r", t: "\t", b: "\b", f: "\f", v: "\v" };
const PUNCT = [
  ">>>=", "...", "<<=", ">>=", "??=", "~/=", ">>>",
  "..", "?.", "??", "=>", "==", "!=", "<=", ">=", "&&", "||", "~/", "++", "--",
  "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<",
];
// 同一首字符仍按原表顺序试匹配，长运算符优先。
const punctByFirst = new Map();
for (const op of PUNCT) {
  if (!punctByFirst.has(op[0])) punctByFirst.set(op[0], []);
  punctByFirst.get(op[0]).push(op);
}
/**
 * 一个值的候选预算：最多 [MAX_VARIANTS] 个、合计最多 [MAX_CHARS] 个字符（免得组合爆炸、撑爆内存）。
 * 候选从不按迭代顺序截断——截掉的正是还没看到的组合，判据会静默漏网（BUG-5783）：
 * - 拼接 / 并集超出预算时改留一组**覆盖集**（[WINDOW]），覆盖集也放不下才溢出；
 * - 方法实参的组合超出 [MAX_VARIANTS] 直接溢出。
 * 溢出抛 [CandidateOverflow]，求值入口接住后按「折叠不了」判红。
 */
export const MAX_VARIANTS = 4096;
export const MAX_CHARS = 8 * 1024 * 1024;

/**
 * 覆盖集的窗口（字符数）。候选超出预算时只保留一组**真实的**候选，满足不变式：任何一个真实候选里
 * 长度为 [WINDOW] 的子串、以及它的头 [WINDOW] 个字符与末 [WINDOW] 个字符，都出现在某个保留的候选
 * 里（拼接见 [seamCovering]，并集见 [minimalCover]）。所以对判据中长度不超过 [WINDOW] 的部分（带
 * 引号的标签名、`closest('rt')`、短选择器片段、节点名比对），覆盖集与完整展开等价；保留的候选都是真实
 * 的值，不会多出误报。更长的匹配（从引号起一直到标签名、`nodeName` 后隔数十个字符、`createTreeWalker`
 * 实参）若跨过一处被覆盖的拼接点，以及在覆盖集上做改变长度的字符串方法（如 `replaceAll` 把长占位符
 * 换成短串）之后的结果，都不保证看得见，见 BUG-5783 第 8 类。
 * 窗口取 16：fushi/lib 里最密的拼接（诊断行、阅读器 CSS、按键桥脚本）在预算内都收得下覆盖集。
 */
export const WINDOW = 16;

/**
 * 候选超出预算、覆盖集也放不下。只由下面的组合函数抛出；接住它的地方（[evaluator] 的
 * `exprValues`，顶层的 `emit` / `checkStrings` / `emitBuffers`，名字解析）把那个表达式判红。
 * 没接住就让测试直接抛错——无论哪条路都不会把截断后的半截候选当成完整的值。
 */
export class CandidateOverflow extends Error {
  constructor() {
    super(`candidates exceed the budget (${MAX_VARIANTS} values / ${MAX_CHARS} chars)`);
  }
}

/** `e` 是 [CandidateOverflow] 时什么都不做（调用方随后判红），否则原样抛出。 */
function expectOverflow(e) {
  if (!(e instanceof CandidateOverflow)) throw e;
}

/** 一组候选在不在预算内：个数不超过 [MAX_VARIANTS]，总字符数不超过 [MAX_CHARS]。 */
function withinBudget(values) {
  if ((values.size ?? values.length) > MAX_VARIANTS) return false;
  let chars = 0;
  for (const v of values) if ((chars += v.length) > MAX_CHARS) return false;
  return true;
}

/** `values` 按 `key` 分组（保持首次出现的顺序）。 */
function groupBy(values, key) {
  const groups = new Map();
  for (const v of values) {
    const k = key(v);
    if (!groups.has(k)) groups.set(k, []);
    groups.get(k).push(v);
  }
  return groups;
}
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
      IDENTIFIER.lastIndex = k;
      if (IDENTIFIER.test(src)) {
        const e = IDENTIFIER.lastIndex;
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
      const op = punctByFirst.get(c)?.find((p) => src.startsWith(p, k)) ?? c;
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

// Internal candidate lists are immutable. Adding one fixed prefix or suffix
// is injective, so an already distinct list stays distinct without hashing
// every growing string at every interpolation in a long template.
const DISTINCT = new WeakSet();
function distinct(values) {
  DISTINCT.add(values);
  return values;
}

/**
 * 候选值列表的拼接：左边每个候选后面接右边每个候选（去重）。在预算内（[withinBudget]）时是完整的
 * 笛卡尔积；超出预算、或有一边已经是覆盖集时，结果是 [seamCovering] 给出的覆盖集（[WINDOW] 的
 * 不变式），覆盖集也超出预算抛 [CandidateOverflow]。已经收成覆盖集的值不再回到完整展开：不然
 * 下一次拼接又要把整组候选逐窗口算一遍，长模板（几十处插值的注入脚本）会变成平方级。
 */
function concatCandidates(left, right) {
  if (left.length === 0 || right.length === 0) return [];
  if (!COVERS.has(left) && !COVERS.has(right)) {
    // 单值天然去重，无需为每一步插值建立映射和弱引用。
    if (left.length === 1 && right.length === 1 && left[0].length + right[0].length <= MAX_CHARS) {
      return [left[0] + right[0]];
    }
    if (right.length === 1 || left.length === 1) {
      const suffix = right.length === 1;
      const source = suffix ? left : right;
      const fixed = suffix ? right[0] : left[0];
      const unique = source.length === 1 || DISTINCT.has(source) ? source : [...new Set(source)];
      if (unique.length <= MAX_VARIANTS) {
        let chars = fixed.length * unique.length;
        for (const value of unique) chars += value.length;
        if (chars <= MAX_CHARS) {
          return distinct(unique.map((value) => suffix ? value + fixed : fixed + value));
        }
      }
    } else {
      const exact = new Set();
      let chars = 0;
      exact: for (const a of left) {
        for (const b of right) {
          const s = a + b;
          if (exact.has(s)) continue;
          exact.add(s);
          chars += s.length;
          if (exact.size > MAX_VARIANTS || chars > MAX_CHARS) break exact;
        }
      }
      if (exact.size <= MAX_VARIANTS && chars <= MAX_CHARS) return distinct([...exact]);
    }
  }
  const out = [...seamCovering(minimalCover(left), minimalCover(right))];
  COVERS.add(out);
  return budgeted(out);
}

/**
 * 拼接 `A + B` 的覆盖集（[WINDOW] 的不变式）。`a + b` 里不完全落在 `a` 或 `b` 内的窗口只取决于
 * 拼接缝两侧的几个字符：
 * - 跨缝的窗口：`a` 的末 `i` 个字符 + `b` 的前 `WINDOW - i` 个字符（`0 < i < WINDOW`）；
 * - `a` 短于窗口时的头窗：`a` + `b` 的前 `WINDOW - |a|` 个字符；
 * - `b` 短于窗口时的尾窗：`a` 的末 `WINDOW - |b|` 个字符 + `b`。
 * 这些「缝」的每种取值至少由一个候选 `a + b` 带出来，每个 `a`、每个 `b` 也至少出现一次（它们自己
 * 内部的窗口）；其余窗口原样继承，所以结果满足同一个不变式。缝的种数超过预算抛 [CandidateOverflow]。
 */
function seamCovering(left, right) {
  /** `a + b` 带出来的缝（与下面按组枚举的键同一个写法）。 */
  const seamsOf = (a, b) => {
    const keys = [];
    for (let i = 1; i < WINDOW; i++) if (a.length >= i && b.length >= WINDOW - i) keys.push(`${i}\0${a.slice(-i)}\0${b.slice(0, WINDOW - i)}`);
    if (a.length < WINDOW) keys.push(`^\0${a}\0${b.slice(0, WINDOW - a.length)}`);
    if (b.length < WINDOW) keys.push(`$\0${a.slice(b.length - WINDOW)}\0${b}`);
    return keys;
  };
  // 要带出来的每种缝：[键, 能带出它的 a 们, 能带出它的 b 们]。
  const wanted = [];
  for (let i = 1; i < WINDOW; i++) {
    const as = groupBy(
      left.filter((a) => a.length >= i),
      (a) => a.slice(-i),
    );
    const bs = groupBy(
      right.filter((b) => b.length >= WINDOW - i),
      (b) => b.slice(0, WINDOW - i),
    );
    if (wanted.length + as.size * bs.size > MAX_VARIANTS * WINDOW) throw new CandidateOverflow();
    for (const [sa, ga] of as) for (const [pb, gb] of bs) wanted.push([`${i}\0${sa}\0${pb}`, ga, gb]);
  }
  for (const a of left.filter((x) => x.length < WINDOW)) {
    const bs = groupBy(right, (b) => b.slice(0, WINDOW - a.length));
    if (wanted.length + bs.size > MAX_VARIANTS * WINDOW) throw new CandidateOverflow();
    for (const [pb, gb] of bs) wanted.push([`^\0${a}\0${pb}`, [a], gb]);
  }
  for (const b of right.filter((x) => x.length < WINDOW)) {
    const as = groupBy(left, (a) => a.slice(b.length - WINDOW));
    if (wanted.length + as.size > MAX_VARIANTS * WINDOW) throw new CandidateOverflow();
    for (const [sa, ga] of as) wanted.push([`$\0${sa}\0${b}`, ga, [b]]);
  }
  const covered = new Set();
  const usedA = new Set();
  const usedB = new Set();
  const out = new Set();
  const emit = (a, b) => {
    out.add(a + b);
    usedA.add(a);
    usedB.add(b);
    for (const k of seamsOf(a, b)) covered.add(k);
  };
  // 同一组里优先挑还没出过场的成员，顺带把「每个 a / b 至少一次」也满足掉。
  const pick = (group, used) => group.find((x) => !used.has(x)) ?? group[0];
  for (const [key, ga, gb] of wanted) if (!covered.has(key)) emit(pick(ga, usedA), pick(gb, usedB));
  for (const a of left) if (!usedA.has(a)) emit(a, right[0]);
  for (const b of right) if (!usedB.has(b)) emit(left[0], b);
  return out;
}

/** 候选值并集（去重；超出预算时收成覆盖集，覆盖集也超出抛 [CandidateOverflow]）。 */
function unionCandidates(lists) {
  if (lists.length === 0) return [];
  const out = new Set();
  for (const list of lists) for (const v of list) out.add(v);
  if (!withinBudget(out)) return budgeted(minimalCover([...out]));
  const values = distinct([...out]);
  // 覆盖集的并集仍是覆盖集（窗口集合取并）。
  if (lists.length > 0 && lists.every((list) => COVERS.has(list))) COVERS.add(values);
  return values;
}

/** 在预算内原样返回，否则抛 [CandidateOverflow]。 */
function budgeted(values) {
  if (!withinBudget(values)) throw new CandidateOverflow();
  return values;
}

/** [pickedValues] 的结果：按名字追到的集合定义（解析器缓存的同一个数组）→ 取出一个元素的候选（溢出记 null）。 */
const PICKED = new WeakMap();

/**
 * 从按名字追到的集合（`lists(name)` / `maps(name)` 的结果，解析器按名字缓存成同一个数组）里取出一个
 * 元素的候选：各定义的槽位取并集。按定义数组缓存：同一张表被成千上万处 `kTable[i]` 引用（生成的
 * 文案常量表）时只并一次，不然每处引用都把整张表并一遍、超出预算时再逐窗口收一遍覆盖集，
 * 总耗时是「表长 × 引用数」。溢出同样缓存，每次引用照样抛 [CandidateOverflow]（引用处判红）。
 * @param {{ elements: string[][] }[]} defs
 * @returns {string[]}
 */
function pickedValues(defs) {
  if (!PICKED.has(defs)) {
    let values = null;
    try {
      values = unionCandidates(defs.flatMap((d) => d.elements));
    } catch (e) {
      expectOverflow(e);
    }
    PICKED.set(defs, values);
  }
  const values = PICKED.get(defs);
  if (values === null) throw new CandidateOverflow();
  return values;
}

/** 已经是覆盖集的候选数组（[minimalCover] / [seamCovering] 的结果），不必再逐窗口算一遍。 */
const COVERS = new WeakSet();

/**
 * 按源顺序贪心保留「带来新窗口」的候选：窗口是长 [WINDOW] 的子串、头窗、尾窗。保留下来的候选的
 * 窗口集合与输入相同，[WINDOW] 说明的不变式照样成立。已经是覆盖集的数组原样返回。
 */
function minimalCover(values) {
  if (COVERS.has(values)) return values;
  if (values.length === 1) {
    // 唯一候选已覆盖自身全部窗口。只标记副本，保留原数组的精确展开语义。
    const single = [values[0]];
    COVERS.add(single);
    return single;
  }
  const ends = new Set();
  const windows = new Set();
  const keep = [];
  let previous = "";
  for (const s of values) {
    let fresh = false;
    for (const end of [`^${s.slice(0, WINDOW)}`, `$${s.slice(-WINDOW)}`]) {
      if (!ends.has(end)) {
        ends.add(end);
        fresh = true;
      }
    }
    // The preceding candidate already contributed every window entirely
    // inside a shared prefix or suffix. Keep all windows crossing a seam.
    const limit = Math.min(previous.length, s.length);
    let prefix = 0;
    while (prefix < limit && previous.charCodeAt(prefix) === s.charCodeAt(prefix)) prefix++;
    let suffix = 0;
    while (suffix < limit && previous.charCodeAt(previous.length - 1 - suffix) === s.charCodeAt(s.length - 1 - suffix)) suffix++;
    const from = Math.max(0, prefix - WINDOW + 1);
    const to = Math.min(s.length, s.length - suffix + WINDOW - 1);
    const before = windows.size;
    addWindowHashes(windows, s, from, to);
    previous = s;
    if (windows.size > before) fresh = true;
    if (fresh) keep.push(s);
  }
  COVERS.add(keep);
  return keep;
}

const HASH_BASE_1 = 0x01000193;
const HASH_BASE_2 = 0x5bd1e995;
/** `B^WINDOW mod 2^32`：滚动哈希移出窗口首字符时用。 */
const powWindow = (base) => {
  let p = 1;
  for (let i = 0; i < WINDOW; i++) p = Math.imul(p, base);
  return p;
};
const HASH_DROP_1 = powWindow(HASH_BASE_1);
const HASH_DROP_2 = powWindow(HASH_BASE_2);

/**
 * `s` 里每个长 [WINDOW] 的子串的滚动哈希（两个 32 位多项式哈希拼成一个 53 位整数；[minimalCover]
 * 只拿它判「这个窗口见没见过」，逐个切子串进 Set 太慢——覆盖集的候选是整段注入脚本）。
 */
function addWindowHashes(out, s, from, to) {
  if (to - from < WINDOW) return;
  let h1 = 0;
  let h2 = 0;
  for (let i = from; i < to; i++) {
    const c = s.charCodeAt(i);
    h1 = (Math.imul(h1, HASH_BASE_1) + c) | 0;
    h2 = (Math.imul(h2, HASH_BASE_2) + c) | 0;
    if (i >= from + WINDOW) {
      const gone = s.charCodeAt(i - WINDOW);
      h1 = (h1 - Math.imul(gone, HASH_DROP_1)) | 0;
      h2 = (h2 - Math.imul(gone, HASH_DROP_2)) | 0;
    }
    if (i >= from + WINDOW - 1) out.add((h1 >>> 0) * 0x200000 + ((h2 >>> 0) & 0x1fffff));
  }
}

/**
 * 集合按顺序拼接的中间结果 `{ empty, values }`（见 evaluator 的 `elementValues`）：`empty` 是可以
 * 一个元素都没有，`values` 是至少一个元素时拼出的候选。这个是「一个元素都没有」。
 */
const EMPTY_JOIN = Object.freeze({ empty: true, values: Object.freeze([]) });

/** 先排 `a` 再排 `b` 的拼接结果：两边都有元素时中间夹分隔符，一边可空时另一边单独成立。 */
function joinConcat(a, b, sep) {
  const lists = [];
  if (a.values.length > 0 && b.values.length > 0) lists.push(concatCandidates(concatCandidates(a.values, sep), b.values));
  if (a.empty) lists.push(b.values);
  if (b.empty) lists.push(a.values);
  return { empty: a.empty && b.empty, values: unionCandidates(lists) };
}

/** 几种可能的拼接结果取并集。 */
function joinUnion(results) {
  return { empty: results.some((r) => r.empty), values: unionCandidates(results.map((r) => r.values)) };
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

/** 括号深度为 0 处按 `sep` 切开（`sep` 是 `,` / `??` 这类 punct）。 */
function splitTopLevel(tokens, sep) {
  const out = [];
  let from = 0;
  let nest = 0;
  for (let k = 0; k < tokens.length; k++) {
    const t = tokens[k];
    if (t.type !== "punct") continue;
    if (["(", "[", "{"].includes(t.value)) nest++;
    else if ([")", "]", "}"].includes(t.value)) nest--;
    else if (nest === 0 && t.value === sep) {
      out.push(tokens.slice(from, k));
      from = k + 1;
    }
  }
  out.push(tokens.slice(from));
  return out;
}

/** 深度 0 的条件表达式 `c ? a : b`：`{ question, colon }`；不是条件表达式时 null。 */
function topLevelTernary(tokens) {
  let nest = 0;
  let question = -1;
  let pending = 0;
  for (let k = 0; k < tokens.length; k++) {
    const t = tokens[k];
    if (t.type !== "punct") continue;
    if (["(", "[", "{"].includes(t.value)) nest++;
    else if ([")", "]", "}"].includes(t.value)) nest--;
    else if (nest !== 0) continue;
    else if (t.value === "?") {
      if (question < 0) question = k;
      pending++;
    } else if (t.value === ":" && question >= 0 && --pending === 0) return { question, colon: k };
  }
  return null;
}

/** `tokens[i]` 起的名字链（`a`、`p.kSel`、`Sel.rt`）：`{ name, end }`。 */
function qualifiedAt(tokens, i) {
  let end = i + 1;
  let name = tokens[i].value;
  while (isPunct(tokens[end], ".") && isId(tokens[end + 1])) {
    name += `.${tokens[end + 1].value}`;
    end += 2;
  }
  return { name, end };
}

/** 集合字面量元素里的控制流（`if` / `for` / 展开）：元素值不是一个表达式。 */
const isCollectionControl = (el) =>
  el.length > 0 && ((isId(el[0]) && (el[0].value === "if" || el[0].value === "for")) || isPunct(el[0], "..."));

/**
 * 列表字面量（可带 `const` 与 `<T>`）的元素 token：`tokens[i]` 起不是列表字面量时 null。
 * 返回 `{ elements, end }`。
 */
function listLiteralAt(tokens, i) {
  const k = typeArgumentsEnd(tokens, i);
  if (k === null || !isPunct(tokens[k], "[")) return null;
  const close = matchForward(tokens, k);
  const elements = splitTopLevel(tokens.slice(k + 1, close), ",").filter((el) => el.length > 0);
  return { elements, end: close + 1 };
}

/**
 * 集合字面量前缀 `const` 与类型实参 `<…>` 之后的位置（没有前缀就是 `i`）；`<` 后面不像类型实参
 * （`a < b` 这种比较）时 null。
 */
function typeArgumentsEnd(tokens, i) {
  let k = i;
  if (isId(tokens[k]) && tokens[k].value === "const") k++;
  if (isPunct(tokens[k], "<")) {
    // 类型实参只看很短一段，`a < b` 这种比较不往后扫。
    let depth = 0;
    const limit = Math.min(tokens.length, k + 16);
    for (; k < limit; k++) {
      if (isPunct(tokens[k], "<")) depth++;
      else if (isPunct(tokens[k], ">") && --depth === 0) break;
      else if (isPunct(tokens[k], ">>")) {
        depth -= 2;
        if (depth <= 0) break;
      } else if (!isId(tokens[k]) && !isPunct(tokens[k], ",") && !isPunct(tokens[k], "?") && !isPunct(tokens[k], ".")) return null;
    }
    if (k >= limit) return null;
    k++;
  }
  return k;
}

/**
 * map 字面量（可带 `const` 与 `<K, V>`）的值 token：`tokens[i]` 起不是 map 字面量（含 set 字面量、
 * 空 `{}`）时 null。返回 `{ values, end }`；带控制流的条目（`if` / `for` / 展开）按数据算。
 */
function mapLiteralAt(tokens, i) {
  let k = typeArgumentsEnd(tokens, i);
  if (k === null || !isPunct(tokens[k], "{")) return null;
  const close = matchForward(tokens, k);
  const entries = splitTopLevel(tokens.slice(k + 1, close), ",").filter((el) => el.length > 0);
  const values = [];
  for (const entry of entries) {
    if (isCollectionControl(entry)) {
      values.push([]);
      continue;
    }
    const colon = entry.findIndex((t, j) => isPunct(t, ":") && depthAt(entry, j) === 0 && topLevelTernary(entry.slice(0, j + 1)) === null);
    if (colon < 0) return null;
    values.push(entry.slice(colon + 1));
  }
  if (values.length === 0) return null;
  return { values, end: close + 1 };
}

/** 字符串上能按值折叠的方法：`(值, 实参候选[]) => 新值`；不在表里的方法结果不当字符串折叠。 */
const STRING_METHODS = {
  replaceAll: (s, [from, to]) => (from === undefined || to === undefined ? null : s.split(from).join(to)),
  replaceFirst: (s, [from, to]) => (from === undefined || to === undefined ? null : s.replace(from, to)),
  toUpperCase: (s) => s.toUpperCase(),
  toLowerCase: (s) => s.toLowerCase(),
  trim: (s) => s.trim(),
  trimLeft: (s) => s.trimStart(),
  trimRight: (s) => s.trimEnd(),
  toString: (s) => s,
  substring: (s, [a, b]) => (isIntText(a) && (b === undefined || isIntText(b)) ? s.substring(Number(a), b === undefined ? undefined : Number(b)) : null),
  padLeft: (s, [w, p = " "]) => (isIntText(w) ? p.repeat(Math.max(0, Number(w) - s.length)) + s : null),
  padRight: (s, [w, p = " "]) => (isIntText(w) ? s + p.repeat(Math.max(0, Number(w) - s.length)) : null),
};

/** 数字字面量的文本是不是整数（`substring(0, 2)`、`'-' * 3` 的实参）。 */
const isIntText = (v) => typeof v === "string" && /^(?:0[xX][0-9a-fA-F]+|\d+)$/.test(v);

/** 字符串上不改值的 getter（`'…'.toJS` 把同一段文本交给 JS）。 */
const STRING_IDENTITY_GETTERS = new Set(["toJS"]);

/**
 * 字符串上结果不是字符串的成员：结果是数据（长度、判断、下标、切分、编码单元 …）。不在这里、
 * 也不在 [STRING_METHODS] / [STRING_IDENTITY_GETTERS] 里的成员（扩展方法等），结果按「接收者的值或
 * 运行期值」两种候选算。
 */
const NON_STRING_MEMBERS = new Set([
  "length", "isEmpty", "isNotEmpty", "hashCode", "runtimeType", "codeUnits", "runes", "characters",
  "contains", "startsWith", "endsWith", "indexOf", "lastIndexOf", "codeUnitAt", "compareTo", "split",
  "allMatches", "matchAsPrefix", "hasMatch", "firstMatch", "stringMatch", "noSuchMethod",
]);

/** 集合上取出单个元素的 getter（`.first` / `.last` / `.single`）。 */
const ELEMENT_GETTERS = new Set(["first", "last", "single"]);

/**
 * 求值器：`resolve(qualifiedName)` 返回一个名字的候选值（字符串数组；追不到返回空数组），
 * `resolve.defined(name)` 说这个名字有没有「值位置上牵涉字面量却折叠不了」的定义，
 * `resolve.lists(name)` 给出名字定义成列表字面量时每个定义的 [elementValues]（按顺序的候选序列 + 槽位并集）。
 *
 * 判据只有一条，`+` 拼接、插值、`?:` / `??` 分支、`join`、字符串方法、`StringBuffer` 共用：
 * **值位置**上的字符串字面量或可追名字折叠不了，就判红（`foldable: false`）。值位置 = 表达式
 * 的值会原样进结果的地方：字符串本身、`+` 的操作数、条件 / `??` 的分支、括号、被 `join` 的
 * 列表元素与分隔符、`replaceAll` 这类字符串方法的接收者与实参、getter / 函数的返回值。
 * 不在值位置的字面量（`m['k']` 的键、任意调用的实参、比较的操作数）只决定一个运行期值，
 * 本身不进结果——它们和参数、调用结果一样是数据，在插值、分支、列表元素、`write` 实参里换成
 * [PLACEHOLDER]。`+` 拼接从严：运行期操作数也判折叠不了（要拼运行期值写插值）。
 */
function evaluator(resolve) {
  const defined = resolve.defined ?? (() => false);
  const lists = resolve.lists ?? (() => []);
  const maps = resolve.maps ?? (() => []);

  /** 字符串 token 的值：`{ values, foldable }`。插值按 [exprValues] 的非严格口径求。 */
  function strValue(tok) {
    let acc = [""];
    let foldable = true;
    for (const part of tok.parts) {
      let values;
      if (part.text !== undefined) values = [part.text];
      else if (part.name !== undefined) {
        values = resolve(part.name);
        if (values.length === 0 && defined(part.name)) foldable = false;
      } else {
        const e = exprValues(part.expr, false);
        values = e.values;
        foldable = foldable && e.foldable;
      }
      acc = concatCandidates(acc, values.length > 0 ? values : [PLACEHOLDER]);
    }
    return { values: acc, foldable };
  }

  const strValues = (tok) => strValue(tok).values;

  /**
   * 一整个表达式的值：`{ values, foldable }`。条件表达式 `?:` 与 `??` 的各分支都是候选值
   * （分支按非严格口径求）。`strictLeaf`（`+` 的括号操作数、名字的定义）时表达式必须整体是
   * 可折叠的拼接链；非严格时只有值位置上折叠不了才算 `foldable: false`，其余是数据。
   * 候选数溢出（[CandidateOverflow]）的表达式值看不全，按折叠不了算（非严格口径下即判红）。
   */
  function exprValues(tokens, strictLeaf) {
    try {
      return exprValuesUnchecked(tokens, strictLeaf);
    } catch (e) {
      expectOverflow(e);
      return { values: [PLACEHOLDER], foldable: false, str: false };
    }
  }

  function exprValuesUnchecked(tokens, strictLeaf) {
    if (tokens.length === 0) return { values: [PLACEHOLDER], foldable: !strictLeaf, str: false };
    const q = topLevelTernary(tokens);
    if (q !== null) {
      const a = exprValues(tokens.slice(q.question + 1, q.colon), false);
      const b = exprValues(tokens.slice(q.colon + 1), false);
      return { values: unionCandidates([a.values, b.values]), foldable: a.foldable && b.foldable, str: a.str || b.str };
    }
    const alternatives = splitTopLevel(tokens, "??");
    if (alternatives.length > 1) {
      const parts = alternatives.map((alt) => exprValues(alt, false));
      return { values: unionCandidates(parts.map((p) => p.values)), foldable: parts.every((p) => p.foldable), str: parts.some((p) => p.str) };
    }
    const whole = chainAt(tokens, 0);
    const covers = whole !== null && whole.end === tokens.length;
    if (covers && whole.foldable) return { values: whole.values, foldable: true, str: whole.hasStrVal };
    if (strictLeaf) return { values: [PLACEHOLDER], foldable: false, str: false };
    return { values: [PLACEHOLDER], foldable: !(covers && whole.red), str: false };
  }

  /**
   * 集合字面量（非严格口径）：`{ elements, foldable, joined }`。
   * - `joined(sep)` 是集合**按顺序**用分隔符 `sep`（候选值）拼起来的结果 `{ empty, values }`：
   *   `empty` 是元素可以一个都没有，`values` 是至少有一个元素时拼出来的候选。展开、集合 `if` /
   *   `for` 改变的是元素的个数与位置，所以按顺序逐个部分拼（相当于对每种元素排列各拼一遍再取
   *   并集，但不枚举排列，组合数只按拼出来的字符串算，见 [concatCandidates]）——`join` /
   *   `writeAll` 拼出来的才是整段注入脚本，不塌成一个「所有元素取并集」的元素。
   * - `elements` 是每个元素自己的槽位直接取并集（展开插进来的元素、集合 `if` 两支、集合 `for` 的
   *   循环体都算），给「取出一个元素」（`[i]` / `.first` / map 取值）用：取出的那个元素可以是其中
   *   任何一个，取并集正是它的语义。它不经过拼接，取元素不受拼接组合数影响。
   */
  function elementValues(elements) {
    const parts = elements.map(elementParts);
    return collectionPart(
      parts.flatMap((p) => p.elements),
      parts.every((p) => p.foldable),
      (sep) => parts.reduce((acc, p) => joinConcat(acc, p.joined(sep), sep), EMPTY_JOIN),
      parts.every((p) => p.slots !== null) ? parts.flatMap((p) => p.slots) : null,
    );
  }

  /**
   * 一个集合部分：自己的槽位、能否折叠、按分隔符拼出的结果（同一个分隔符只拼一次）。
   * `slots` 是形状定死时按位置排的槽位（第 k 个元素的候选）：只有普通元素、以及展开形状定死的
   * 已知列表时才有；集合 `if` / `for`、展开运行期集合让元素个数与位置变成运行期的，是 null。
   * 取元素的下标是整数字面量时按它取那一个槽位（[pickValues]）。
   * @param {string[][]} elements
   * @param {boolean} foldable
   * @param {(sep: string[]) => { empty: boolean, values: string[] }} join
   * @param {string[][] | null} [slots]
   */
  function collectionPart(elements, foldable, join, slots = null) {
    const memo = new Map();
    return {
      elements,
      foldable,
      slots,
      joined(sep) {
        const key = JSON.stringify(sep);
        if (!memo.has(key)) memo.set(key, join(sep));
        return memo.get(key);
      },
    };
  }

  /**
   * 一个集合元素（[collectionPart]）。按顺序拼出的结果：
   * - 普通表达式：恰好一个元素；
   * - `if (c) a else b`：`a` 或 `b` 拼出的结果；没有 `else` 时还可以一个元素都没有；
   * - `for (…) e`：`e` 重复的次数是运行期的，取 0、1、2 次（相邻两轮之间拼出来的东西也看得见；
   *   循环变量本身是数据，见 BUG-5783）；
   * - `...xs` / `...?xs`：已知列表（列表字面量、追得到的列表名）按顺序原样插入它的元素，名字有
   *   多个定义时每个定义各是一种候选；运行期集合是「没有元素」或「一个运行期元素」。
   */
  function elementParts(el) {
    if (isId(el[0]) && el[0].value === "if" && isPunct(el[1], "(")) {
      const close = matchForward(el, 1);
      const rest = el.slice(close + 1);
      const elseAt = rest.findIndex((t, k) => isId(t) && t.value === "else" && depthAt(rest, k) === 0);
      const then = elementParts(elseAt < 0 ? rest : rest.slice(0, elseAt));
      const otherwise = elseAt < 0 ? null : elementParts(rest.slice(elseAt + 1));
      return collectionPart(
        [...then.elements, ...(otherwise?.elements ?? [])],
        then.foldable && (otherwise?.foldable ?? true),
        (sep) => joinUnion([then.joined(sep), otherwise === null ? EMPTY_JOIN : otherwise.joined(sep)]),
      );
    }
    if (isId(el[0]) && el[0].value === "for" && isPunct(el[1], "(")) {
      const body = elementParts(el.slice(matchForward(el, 1) + 1));
      return collectionPart(body.elements, body.foldable, (sep) => {
        const once = body.joined(sep);
        return joinUnion([EMPTY_JOIN, once, joinConcat(once, once, sep)]);
      });
    }
    if (isPunct(el[0], "...")) {
      const rest = el.slice(isPunct(el[1], "?") ? 2 : 1);
      const lit = rest.length > 0 ? listLiteralAt(rest, 0) : null;
      if (lit !== null && lit.end === rest.length) return elementValues(lit.elements);
      if (rest.length > 0 && isId(rest[0]) && qualifiedAt(rest, 0).end === rest.length) {
        const defs = lists(qualifiedAt(rest, 0).name);
        if (defs.length > 0) {
          return collectionPart(
            defs.flatMap((d) => d.elements),
            defs.every((d) => d.foldable),
            (sep) => joinUnion(defs.map((d) => d.joined(sep))),
            defs.length === 1 ? defs[0].slots : null,
          );
        }
      }
      return collectionPart([[PLACEHOLDER]], true, () => ({ empty: true, values: [PLACEHOLDER] }));
    }
    const e = exprValues(el, false);
    return collectionPart([e.values], e.foldable, () => ({ empty: false, values: e.values }), [e.values]);
  }

  /**
   * 从集合（同一个名字的几种定义，或一个集合字面量）里取出一个元素，`tokens[at]` 起是取元素的写法
   * （`[i]` / `.first` / `.last` / `.single` / `.elementAt(i)`，见 [elementPickEnd]）。每种定义的形状
   * 都定死（`slots`）、下标是整数字面量时只取那个槽位——生成的文案常量表 `_literalTable[1104]`
   * 取出的就是那一条文案；其余（运行期下标、形状随运行期变）取各槽位的并集（[pickedValues]）。
   * @returns {string[]}
   */
  function pickValues(defs, tokens, at) {
    return exactPick(defs, tokens, at) ?? pickedValues(defs);
  }

  /** [pickValues] 能按位置取时取到的候选；按位置取不了（或下标全越界）时 null。 */
  function exactPick(defs, tokens, at) {
    if (defs.some((d) => d.slots === null)) return null;
    const literalIndex = (e) => (e.foldable && e.values.length > 0 && e.values.every(isIntText) ? e.values.map(Number) : null);
    let positions;
    if (isPunct(tokens[at], "[")) {
      const index = literalIndex(exprValues(tokens.slice(at + 1, matchForward(tokens, at)), false));
      if (index === null) return null;
      positions = () => index;
    } else {
      const member = tokens[at + 1].value;
      if (member === "first") positions = () => [0];
      else if (member === "last") positions = (slots) => [slots.length - 1];
      else if (member === "single") positions = (slots) => (slots.length === 1 ? [0] : []);
      else {
        const call = argValues(tokens, at + 2);
        const index = call.args.length === 1 ? literalIndex({ foldable: call.foldable, values: call.args[0] }) : null;
        if (index === null) return null;
        positions = () => index;
      }
    }
    const hits = defs.flatMap((d) => positions(d.slots).filter((k) => k >= 0 && k < d.slots.length).map((k) => d.slots[k]));
    return hits.length > 0 ? unionCandidates(hits) : null;
  }

  /**
   * 几个集合（同一个集合的几种定义）按分隔符候选值拼起来（`List.join` / `StringBuffer.writeAll`）：
   * 每个集合拼出的候选取并集；元素可以一个都没有时含空串。
   */
  function joinElements(collections, separators) {
    const { empty, values } = joinUnion(collections.map((c) => c.joined(separators)));
    return unionCandidates([values, empty ? [""] : []]);
  }

  /** 调用实参（非严格口径）：`{ args: values[][], foldable, end }`；命名实参丢掉。 */
  function argValues(tokens, open) {
    const close = matchForward(tokens, open);
    const raw = splitTopLevel(tokens.slice(open + 1, close), ",").filter((a) => a.length > 0 && !(isId(a[0]) && isPunct(a[1], ":")));
    const parts = raw.map((a) => exprValues(a, false));
    return { args: parts.map((p) => p.values), foldable: parts.every((p) => p.foldable), end: close + 1 };
  }

  /**
   * `tokens[i]` 起的一个操作数：字符串、数字、（带前缀的）名字、`名字(…)` 调用、括号里的表达式、
   * `switch` 表达式、集合字面量（接 `.join(…)` / 取元素）。返回 `{ values, foldable, red, end, str,
   * sval, num }`：`foldable` 是值能折叠，`red` 是值位置上有字面量 / 可追名字折叠不了（运行期值
   * `foldable: false, red: false`），`str` 是操作数在语法上就是字符串（字面量、`join`、字符串方法），
   * `sval` 是名字追到了字符串定义——名字按名追、会撞上别处同名的局部变量（`left`、`h`），所以它
   * 只让折叠出的值多一段字面量，不让 `left + width` 这种数值加法算成字符串拼接、按 `+` 的从严
   * 口径判红；`num` 是数字字面量（只给 `substring(0, 2)` 这类实参与 `'-' * 3` 用）；不是操作数时 null。
   */
  function operandAt(tokens, i) {
    const t = tokens[i];
    if (isStr(t)) {
      const s = strValue(t);
      return finishOperand(tokens, { values: s.values, foldable: s.foldable, red: !s.foldable, end: i + 1, str: true });
    }
    if (t !== undefined && t.type === "num") return { values: [t.value], foldable: true, red: false, end: i + 1, num: true };
    // `switch (x) { p => e, … }`：各分支的 `e` 都是候选值（与 `?:` 同口径）；语句形态不认。
    if (isId(t) && t.value === "switch" && isPunct(tokens[i + 1], "(")) {
      const sw = switchExpressionAt(tokens, i);
      if (sw !== null) return finishOperand(tokens, sw);
    }
    if (isId(t) || isPunct(t, "[") || isPunct(t, "<") || isPunct(t, "{")) {
      const list = listLiteralAt(tokens, i);
      if (list !== null) {
        const after = tokens[list.end + 1];
        if (isPunct(tokens[list.end], ".") && isId(after) && after.value === "join" && isPunct(tokens[list.end + 2], "(")) {
          const els = elementValues(list.elements);
          const sep = argValues(tokens, list.end + 2);
          const ok = els.foldable && sep.foldable;
          return finishOperand(tokens, { values: joinElements([els], sep.args[0] ?? [""]), foldable: ok, red: !ok, end: sep.end, str: true });
        }
        // `['rt', 'rp'].first` / `[…][0]` / `[…].elementAt(0)`：取出的元素在值位置。
        const pick = elementPickEnd(tokens, list.end);
        if (pick !== null) {
          const els = elementValues(list.elements);
          return finishOperand(tokens, { values: pickValues([els], tokens, list.end), foldable: els.foldable, red: !els.foldable, end: pick, sval: true });
        }
        return null;
      }
      const map = mapLiteralAt(tokens, i);
      if (map !== null) {
        // `{'a': 'rt'}['a']`：map 取出的值在值位置（键是数据，取并集）。
        if (!isPunct(tokens[map.end], "[")) return null;
        const els = elementValues(map.values);
        return finishOperand(tokens, { values: unionCandidates(els.elements), foldable: els.foldable, red: !els.foldable, end: matchForward(tokens, map.end) + 1, sval: true });
      }
    }
    if (isId(t)) {
      const { name, end } = qualifiedAt(tokens, i);
      // `名字(…)`：getter / 函数式定义的返回值，实参是数据。
      if (isPunct(tokens[end], "(")) {
        const values = resolve(`${name}()`);
        if (values.length > 0 || defined(`${name}()`)) {
          const args = argValues(tokens, end);
          const ok = values.length > 0;
          return finishOperand(tokens, { values: ok ? values : [PLACEHOLDER], foldable: ok, red: !ok, end: args.end, sval: ok });
        }
      }
      // `kParts.join(…)`：名字定义成列表字面量。
      const dot = name.lastIndexOf(".");
      if (dot > 0 && name.slice(dot + 1) === "join" && isPunct(tokens[end], "(")) {
        const defs = lists(name.slice(0, dot));
        if (defs.length > 0) {
          const sep = argValues(tokens, end);
          const ok = defs.every((d) => d.foldable) && sep.foldable;
          const values = joinElements(defs, sep.args[0] ?? [""]);
          return finishOperand(tokens, { values, foldable: ok, red: !ok, end: sep.end, str: true });
        }
      }
      // `kTags[i]` / `kMap['k']`：名字定义成列表 / map 字面量，取出的元素（map 取值）在值位置。
      if (isPunct(tokens[end], "[")) {
        const defs = lists(name);
        const picked = defs.length > 0 ? defs : maps(name);
        if (picked.length > 0) {
          const close = matchForward(tokens, end);
          const ok = picked.every((d) => d.foldable);
          // map 的取值键是数据（槽位按值的位置排，与键无关），只取并集。
          const values = defs.length > 0 ? pickValues(defs, tokens, end) : pickedValues(picked);
          return finishOperand(tokens, { values, foldable: ok, red: !ok, end: close + 1, sval: true });
        }
      }
      const values = resolve(name);
      if (values.length === 0 && !defined(name) && dot > 0) {
        const receiver = name.slice(0, dot);
        // `kTags.first` / `kTags.elementAt(0)`：已知列表取元素。
        const pick = elementPickEnd(tokens, end - 2);
        const defs = pick !== null ? lists(receiver) : [];
        if (defs.length > 0) {
          const ok = defs.every((d) => d.foldable);
          return finishOperand(tokens, { values: pickValues(defs, tokens, end - 2), foldable: ok, red: !ok, end: pick, sval: true });
        }
        // `kTpl.replaceAll(…)` / `G.rt.toUpperCase()`：末段是接收者上的成员。接收者是可追名字时按它的值
        // 交给 [finishOperand]（与字面量接收者同一条路）。
        const rv = resolve(receiver);
        if (rv.length > 0) return finishOperand(tokens, { values: rv, foldable: true, red: false, end: end - 2, sval: true });
        if (defined(receiver)) return finishOperand(tokens, { values: [PLACEHOLDER], foldable: false, red: true, end: end - 2 });
      }
      const ok = values.length > 0;
      return finishOperand(tokens, { values: ok ? values : [PLACEHOLDER], foldable: ok, red: !ok && defined(name), end, sval: ok });
    }
    if (isPunct(t, "(")) {
      const close = matchForward(tokens, i);
      const inner = tokens.slice(i + 1, close);
      const e = exprValues(inner, true);
      return finishOperand(tokens, { values: e.values, foldable: e.foldable, red: !e.foldable && !exprValues(inner, false).foldable, end: close + 1 });
    }
    return null;
  }

  /** `tokens[i]` 是 `switch`：表达式形态（每个分支都是 `模式 => 值`）时的操作数，否则 null。 */
  function switchExpressionAt(tokens, i) {
    const close = matchForward(tokens, i + 1);
    if (!isPunct(tokens[close + 1], "{")) return null;
    const bodyClose = matchForward(tokens, close + 1);
    const cases = splitTopLevel(tokens.slice(close + 2, bodyClose), ",").filter((c) => c.length > 0);
    const arms = [];
    for (const c of cases) {
      const arrow = c.findIndex((tok, k) => isPunct(tok, "=>") && depthAt(c, k) === 0);
      if (arrow < 0) return null;
      arms.push(exprValues(c.slice(arrow + 1), false));
    }
    if (arms.length === 0) return null;
    const ok = arms.every((a) => a.foldable);
    return { values: unionCandidates(arms.map((a) => a.values)), foldable: ok, red: !ok, end: bodyClose + 1, str: arms.some((a) => a.str) };
  }

  /**
   * 集合在 `tokens[at]` 处接取元素（`.first` / `.last` / `.single` / `[…]` / `.elementAt(…)`）时，
   * 取元素表达式的终点；不是取元素时 null。
   */
  function elementPickEnd(tokens, at) {
    if (isPunct(tokens[at], "[")) return matchForward(tokens, at) + 1;
    if (!isPunct(tokens[at], ".") || !isId(tokens[at + 1])) return null;
    const member = tokens[at + 1].value;
    if (ELEMENT_GETTERS.has(member) && !isPunct(tokens[at + 2], "(")) return at + 2;
    if (member === "elementAt" && isPunct(tokens[at + 2], "(")) return matchForward(tokens, at + 2) + 1;
    return null;
  }

  /**
   * 操作数后面的后缀。接收者是字符串（字面量 / 可追名字）时，结果仍在值位置：
   * - 能按值折叠的方法 / 运算（[STRING_METHODS]、[STRING_IDENTITY_GETTERS]、`[i]`、`* n`、`!`）照常
   *   折叠；接收者或实参在值位置上折叠不了时判红；实参是运行期值（`RegExp(…)`、变量下标）时结果是数据；
   * - 结果不是字符串的成员（[NON_STRING_MEMBERS]：`length`、`contains`、`split` …）是数据；
   * - 其余成员（`'rt'.foo()`、扩展方法 `nullIfEmpty`）的结果按「接收者的值或运行期值」两种候选算：
   *   扩展方法多半原样返回接收者，宁多不漏；不判红（它们大多是 UI 文案上的空串处理，判红只会误报）。
   * 接收者不是字符串时，任何后缀的结果都是数据。
   */
  function finishOperand(tokens, op) {
    let cur = op;
    for (;;) {
      const next = tokens[cur.end];
      // `!` 非空断言不改值。
      if (isPunct(next, "!")) {
        cur = { ...cur, end: cur.end + 1 };
        continue;
      }
      if ((cur.str !== true && cur.sval !== true) || next === undefined || next.type !== "punct") break;
      let fold = null;
      if (next.value === ".") {
        const member = isId(tokens[cur.end + 1]) ? tokens[cur.end + 1].value : null;
        if (member === null) break;
        if (STRING_IDENTITY_GETTERS.has(member) && !isPunct(tokens[cur.end + 2], "(")) {
          cur = { ...cur, end: cur.end + 2 };
          continue;
        }
        if (NON_STRING_MEMBERS.has(member)) break;
        if (!Object.hasOwn(STRING_METHODS, member) || !isPunct(tokens[cur.end + 2], "(")) {
          // 认不出的成员（扩展方法 `nullIfEmpty` / `ifEmptyNull()`、`let(…)` …）：结果可能就是接收者，
          // 也可能是别的运行期值——两种都是候选（宁多不漏），接收者的值不因换了个写法就从判据里消失。
          const memberEnd = isPunct(tokens[cur.end + 2], "(") ? matchForward(tokens, cur.end + 2) + 1 : cur.end + 2;
          cur = { ...cur, values: unionCandidates([cur.values, [PLACEHOLDER]]), end: memberEnd };
          continue;
        }
        const call = argValues(tokens, cur.end + 2);
        fold = { apply: STRING_METHODS[member], args: call.args, foldable: call.foldable, end: call.end };
      } else if (next.value === "[") {
        const close = matchForward(tokens, cur.end);
        const index = exprValues(tokens.slice(cur.end + 1, close), false);
        fold = { apply: (s, [k]) => (isIntText(k) ? (s[Number(k)] ?? null) : null), args: [index.values], foldable: index.foldable, end: close + 1 };
      } else if (next.value === "*") {
        // 只认语法上的字符串（`'-' * 3`）：名字按名追会撞上同名的数值局部变量（`value * 60000`），
        // 与 `+` 不把 `left + width` 算成拼接同一个道理。
        if (cur.str !== true) break;
        const count = operandAt(tokens, cur.end + 1);
        if (count === null || count.num !== true) break;
        fold = { apply: (s, [n]) => (isIntText(n) ? s.repeat(Number(n)) : null), args: [count.values], foldable: true, end: count.end };
      } else break;
      if (!cur.foldable || !fold.foldable) {
        cur = { values: [PLACEHOLDER], foldable: false, red: true, end: fold.end };
        break;
      }
      // 实参是 `RegExp(…)` 之类的运行期值：结果看不见，按数据算（接收者照样作为一段字面量出现）。
      // 实参有多个候选时每个组合都算一遍（宁多不漏）。
      const all = [];
      if (!fold.args.some((a) => a.includes(PLACEHOLDER))) {
        for (const v of cur.values) {
          for (const combo of cartesian(fold.args)) {
            const r = fold.apply(v, combo);
            if (r !== null) all.push(r);
          }
        }
      }
      if (all.length === 0) {
        cur = { values: [PLACEHOLDER], foldable: false, red: false, end: fold.end };
        break;
      }
      cur = { values: unionCandidates([all]), foldable: true, red: false, end: fold.end, str: true };
    }
    const next = tokens[cur.end];
    if (next !== undefined && next.type === "punct" && ["(", "[", ".", "?.", "!", "*", "/", "%", "~/", ".."].includes(next.value)) {
      let end = cur.end;
      // 吃掉后缀链，免得调用实参里的东西被当成外层拼接的操作数。
      while (tokens[end] !== undefined && tokens[end].type === "punct" && ["(", "[", ".", "?.", "!"].includes(tokens[end].value)) {
        if (tokens[end].value === "(" || tokens[end].value === "[") end = matchForward(tokens, end) + 1;
        else end += isId(tokens[end + 1]) ? 2 : 1;
      }
      return { values: [PLACEHOLDER], foldable: false, red: cur.red === true, end: Math.max(end, cur.end + 1), opaque: true, inner: cur };
    }
    return cur;
  }

  /** `tokens[i]` 起的 `operand (+ operand)*`；第一个 token 不是操作数时 null。 */
  function chainAt(tokens, i) {
    const first = operandAt(tokens, i);
    if (first === null) return null;
    let { values, foldable, end } = first;
    let red = first.red === true;
    let operands = 1;
    let hasStr = first.str === true;
    let hasStrVal = hasStr || first.sval === true;
    let numeric = first.num === true;
    while (isPunct(tokens[end], "+")) {
      const next = operandAt(tokens, end + 1);
      if (next === null) {
        foldable = false;
        end += 1;
        break;
      }
      hasStr = hasStr || next.str === true;
      numeric = numeric || next.num === true;
      hasStrVal = hasStrVal || next.str === true || next.sval === true;
      red = red || next.red === true;
      values = concatCandidates(values, next.values);
      foldable = foldable && next.foldable;
      end = next.end;
      operands++;
    }
    // 有数字字面量操作数的 `+` 是数值加法（Dart 里 String + int 编不过）：名字追到的字符串是撞名。
    if (numeric && !hasStr) hasStrVal = false;
    // `+` 拼接从严：有字符串参与、整体却折叠不了就判红（含运行期操作数）。
    if (operands > 1 && hasStr && !foldable) red = true;
    return { values, foldable, red, end, operands, hasStr, hasStrVal, first };
  }

  return { strValue, strValues, chainAt, exprValues, elementValues, joinElements, argValues };
}

/** `tokens[k]` 所在的括号深度（相对 `tokens[0]`）。 */
function depthAt(tokens, k) {
  let nest = 0;
  for (let j = 0; j < k; j++) {
    const t = tokens[j];
    if (t.type !== "punct") continue;
    if (["(", "[", "{"].includes(t.value)) nest++;
    else if ([")", "]", "}"].includes(t.value)) nest--;
  }
  return nest;
}

/** 各位置候选值的组合（超过 [MAX_VARIANTS] 抛 [CandidateOverflow]）。 */
function cartesian(lists) {
  let acc = [[]];
  for (const list of lists) {
    const next = [];
    for (const a of acc) {
      for (const v of list) {
        next.push([...a, v]);
        if (next.length > MAX_VARIANTS) throw new CandidateOverflow();
      }
    }
    acc = next;
  }
  return acc;
}

/** 拼接链左边界前不能是这些（它们把左边的东西绑成了更大的表达式）。 */
const BINDS_LEFT = new Set([".", "?.", "!", "*", "/", "%", "~/", "-", ".."]);

/** `StringBuffer` 的写方法（`writeln` 末尾补换行）。 */
const BUFFER_WRITES = new Set(["write", "writeln", "writeAll", "writeCharCode"]);

/**
 * `src` 里每段字符串表达式的运行时值（相邻字面量、插值、`+` 拼接、`join`、字符串方法都已折叠；
 * 同一个 `StringBuffer` 的写入按源码顺序拼成一段），以及折叠不了的表达式。
 * @param {string} src
 * @param {(name: string) => string[]} [resolve] 名字 → 候选值；默认只认本文件里的定义。
 * @returns {{ literals: string[], unfoldable: string[] }}
 */
export function dartStringExpressions(src, resolve, tokens = tokenizeDart(src)) {
  const lookup = resolve ?? fileResolver(tokens);
  const ev = evaluator(lookup);
  const { strValue, chainAt, exprValues, elementValues, joinElements } = ev;
  const lists = lookup.lists ?? (() => []);
  const literals = [];
  const unfoldable = [];
  const text = (from, to) => src.slice(from.start, to.end);

  /** 每个字符串 token（含插值里嵌套的）：插值折叠不了就判红。 */
  function checkStrings(list) {
    for (const t of list) {
      if (!isStr(t)) continue;
      let foldable;
      try {
        foldable = strValue(t).foldable;
      } catch (e) {
        expectOverflow(e);
        foldable = false;
      }
      if (!foldable) unfoldable.push(src.slice(t.start, t.end));
      for (const part of t.parts) if (part.expr !== undefined) checkStrings(part.expr);
    }
  }

  function emit(list) {
    let i = 0;
    while (i < list.length) {
      const t = list[i];
      // 先把插值里的字符串表达式按同一套规则过一遍（插值里的字面量另算一段）。
      if (isStr(t)) for (const part of t.parts) if (part.expr !== undefined) emit(part.expr);
      // 被声明 / 赋值的名字（`k = …`）与成员名（`.k`）不是取值。
      if (isId(t) && (isPunct(list[i + 1], "=") || isPunct(list[i - 1], ".") || isPunct(list[i - 1], "?.") || isPunct(list[i - 1], ".."))) {
        i++;
        continue;
      }
      let chain = null;
      try {
        chain = isStr(t) || isId(t) || isPunct(t, "(") || isPunct(t, "[") || isPunct(t, "<") ? chainAt(list, i) : null;
      } catch (e) {
        // 候选数溢出：这段表达式的值看不全，按折叠不了判红（不截断成半截候选）。
        expectOverflow(e);
        const end = Math.max(expressionEnd(list, i), i + 1);
        unfoldable.push(text(list[i], list[end - 1]));
        i = end;
        continue;
      }
      // 名字拼名字（`kHead + kRt + kTail`）全都追得到时也是一段字符串；追不全的按数据 / 数值放过。
      const constChain = chain !== null && chain.operands > 1 && chain.foldable && chain.hasStrVal;
      if (chain === null || (!chain.hasStr && !isStr(t) && !constChain && !chain.first.red && !chain.first.str && !chain.first.sval)) {
        i++;
        continue;
      }
      if (chain.operands > 1 && (chain.hasStr || constChain)) {
        const prev = list[i - 1];
        const boundLeft = prev !== undefined && prev.type === "punct" && (BINDS_LEFT.has(prev.value) || prev.value === "+=");
        if (chain.red || (chain.hasStr && boundLeft)) unfoldable.push(text(list[i], list[chain.end - 1]));
        // 拼接链里的插值、括号 / 调用实参里的子表达式同样要扫。
        for (let k = i + 1; k < chain.end; k++) {
          if (isStr(list[k])) for (const part of list[k].parts) if (part.expr !== undefined) emit(part.expr);
          if (isPunct(list[k], "(") || isPunct(list[k], "[") || isPunct(list[k], "{")) {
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
        literals.push(...strValue(t).values);
        // 字符串方法折叠后的值（`'…XX…'.replaceAll('XX', 'rt')`）另算一段。
        const folded = chain.first.opaque ? chain.first.inner : chain.first;
        if (folded.end > i + 1) literals.push(...folded.values);
        i++;
        continue;
      }
      // 名字 / 括号 / 列表起头、带字符串的单个操作数（`kParts.join()`、`'…'.replaceAll(…)`）。
      // 光引用一个名字（`kScript`、`html`、`sel()`、`kTags[0]`）不产生新文本：值在定义处已经
      // 按定义所在文件查过；在引用处再算一遍只会把别的文档的脚本、撞名的局部变量算到这里。
      const folded = chain.first.opaque ? chain.first.inner : chain.first;
      if (chain.first.red) unfoldable.push(text(list[i], list[chain.first.end - 1]));
      if (folded.str === true) literals.push(...folded.values);
      for (let k = i; k < chain.end; k++) {
        if (isStr(list[k])) for (const part of list[k].parts) if (part.expr !== undefined) emit(part.expr);
        if (isPunct(list[k], "(") || isPunct(list[k], "[") || isPunct(list[k], "{")) {
          const close = matchForward(list, k);
          emit(list.slice(k + 1, close));
          k = close;
        }
      }
      i = chain.end;
    }
  }

  /**
   * 同一个 `StringBuffer` 的写入（`b.write(…)`、级联 `..write(…)`、`writeAll`）按源码顺序拼成
   * 一段：注入脚本拆在几次 `write` 里时判据照样看得见。缓冲区按接收者名字认（`b = StringBuffer(`
   * 重新开一段）；没名字的级联（`StringBuffer()..write(…)`）自成一段。构造器的初始内容
   * `StringBuffer('…')` 是缓冲区的第一段。实参按非严格口径求：运行期值是数据，牵涉字面量 /
   * 可追名字却折叠不了的判红。缓冲区的候选数溢出（[CandidateOverflow]）时那次写入判红，缓冲区
   * 记成 null：之后的写入不再拼，也不出半截候选。
   */
  function emitBuffers(list) {
    const buffers = new Map();
    const order = [];
    /** `values` 是这次写入的候选值（惰性：求值本身也可能溢出）；`where` 是溢出时判红的原文。 */
    const append = (key, where, values) => {
      if (!buffers.has(key)) {
        buffers.set(key, [""]);
        order.push(key);
      }
      const current = buffers.get(key);
      if (current === null) return;
      try {
        buffers.set(key, concatCandidates(current, values()));
      } catch (e) {
        expectOverflow(e);
        buffers.set(key, null);
        unfoldable.push(where);
      }
    };
    for (let i = 0; i < list.length; i++) {
      const t = list[i];
      // 构造 `StringBuffer(初始内容)`：`b = StringBuffer(` / `final StringBuffer b = new StringBuffer(`
      // 让同名缓冲区重新开一段；构造器的实参是这个缓冲区的第一段（值位置，与 `write` 同口径）。
      if (isId(t) && t.value === "StringBuffer" && isPunct(list[i + 1], "(") && !isPunct(list[i - 1], ".") && !isPunct(list[i - 1], "?.")) {
        const key = bufferOwner(list, i);
        if (!key.startsWith("#") && buffers.has(key)) {
          buffers.set(`${key}#${i}`, buffers.get(key));
          order[order.indexOf(key)] = `${key}#${i}`;
          buffers.delete(key);
        }
        const close = matchForward(list, i + 1);
        const args = splitTopLevel(list.slice(i + 2, close), ",").filter((a) => a.length > 0);
        if (args.length > 0) {
          const e = exprValues(args[0], false);
          if (!e.foldable) unfoldable.push(text(t, list[close]));
          append(key, text(t, list[close]), () => e.values);
        }
        continue;
      }
      const op = list[i + 1];
      if (!(isPunct(op, ".") || isPunct(op, ".."))) continue;
      const method = list[i + 2];
      if (!isId(method) || !BUFFER_WRITES.has(method.value) || !isPunct(list[i + 3], "(")) continue;
      // 接收者：`b.write(` 的 `b`；级联 `x..write(` 往回找到级联的起头名字（`StringBuffer()` 起头算匿名）。
      let key;
      if (isPunct(op, ".")) {
        if (!isId(t) || isPunct(list[i - 1], ".") || isPunct(list[i - 1], "?.")) continue;
        key = t.value;
      } else {
        key = cascadeKey(list, i + 1);
        if (key === null) continue;
      }
      const close = matchForward(list, i + 3);
      const args = splitTopLevel(list.slice(i + 4, close), ",").filter((a) => a.length > 0);
      const where = text(method, list[close]);
      if (method.value === "writeAll") {
        const lit = args.length > 0 ? listLiteralAt(args[0], 0) : null;
        const sep = args.length > 1 ? exprValues(args[1], false) : { values: [""], foldable: true };
        // 实参是已知列表名：与 `kParts.join()` 同一条路，按元素值拼。
        const named = args.length > 0 && isId(args[0][0]) && qualifiedAt(args[0], 0).end === args[0].length ? lists(qualifiedAt(args[0], 0).name) : [];
        if (lit !== null && lit.end === args[0].length) {
          const els = elementValues(lit.elements);
          if (!els.foldable || !sep.foldable) unfoldable.push(where);
          append(key, where, () => joinElements([els], sep.values));
        } else if (named.length > 0) {
          if (!named.every((d) => d.foldable) || !sep.foldable) unfoldable.push(where);
          append(key, where, () => joinElements(named, sep.values));
        } else {
          const e = args.length > 0 ? exprValues(args[0], false) : { values: [PLACEHOLDER], foldable: true };
          if (!e.foldable || !sep.foldable) unfoldable.push(where);
          append(key, where, () => e.values);
        }
      } else if (method.value === "writeCharCode") append(key, where, () => [PLACEHOLDER]);
      else {
        const e = args.length > 0 ? exprValues(args[0], false) : { values: [""], foldable: true };
        if (!e.foldable) unfoldable.push(where);
        append(key, where, () => concatCandidates(e.values, method.value === "writeln" ? ["\n"] : [""]));
      }
    }
    for (const key of order) if (buffers.get(key) !== null) literals.push(...buffers.get(key));
  }

  checkStrings(tokens);
  emit(tokens);
  emitBuffers(tokens);
  return { literals, unfoldable: [...new Set(unfoldable)] };
}

/**
 * 级联 `..` 在 `list[at]`：缓冲区的键。起头是名字就是那个名字；起头是 `StringBuffer(…)` 时，
 * `b = StringBuffer()..write(…)` 算 `b`，其余按起头位置自成一段；认不出起头时 null。
 */
function cascadeKey(list, at) {
  let k = at - 1;
  for (;;) {
    const t = list[k];
    if (t === undefined) return null;
    if (isPunct(t, ")") || isPunct(t, "]")) {
      // 往回跳过配对的括号。
      const open = t.value === ")" ? "(" : "[";
      let depth = 0;
      for (; k >= 0; k--) {
        if (isPunct(list[k], t.value)) depth++;
        else if (isPunct(list[k], open) && --depth === 0) break;
      }
      k--;
      continue;
    }
    if (isId(t)) {
      if (isPunct(list[k - 1], "..") || isPunct(list[k - 1], ".") || isPunct(list[k - 1], "?.")) {
        k -= 2;
        continue;
      }
      return t.value === "StringBuffer" ? bufferOwner(list, k) : t.value;
    }
    return null;
  }
}

/**
 * `list[k]` 是构造器 `StringBuffer(` 的名字：缓冲区的键。`b = StringBuffer(` / `b = new StringBuffer(`
 * 算 `b`；其余（实参里、级联起头、`return StringBuffer(…)`）按构造位置自成一段 `#cascade<k>`。
 */
function bufferOwner(list, k) {
  let p = k - 1;
  if (isId(list[p]) && list[p].value === "new") p--;
  if (isPunct(list[p], "=") && isId(list[p - 1])) return list[p - 1].value;
  return `#cascade${k}`;
}

/** 兼容入口：只要值（单文件解析）。 */
export function dartStringLiterals(src, resolve) {
  return dartStringExpressions(src, resolve).literals;
}

const NOT_FUNCTION_NAMES = new Set(["if", "for", "while", "switch", "catch", "return", "assert", "super", "this", "on", "await", "throw", "new", "const", "else", "do", "try", "print"]);

/** `tokens[from]` 起的表达式到 `;` / `,` / 配对外的 `)` `}` 为止的终点。 */
function expressionEnd(tokens, from, stopAtComma = true) {
  // 集合字面量开头的类型实参（`<String, String>{…}`）里的逗号不是表达式的终点。
  let end = typeArgumentsEnd(tokens, from) ?? from;
  let nest = 0;
  for (; end < tokens.length; end++) {
    const v = tokens[end];
    if (v.type !== "punct") continue;
    if (["(", "[", "{"].includes(v.value)) nest++;
    else if ([")", "]", "}"].includes(v.value)) {
      if (nest === 0) break;
      nest--;
    } else if (nest === 0 && (v.value === ";" || (stopAtComma && v.value === ","))) break;
  }
  return end;
}

/**
 * 一组 token 里的名字定义：`[{ name, depth, valueTokens }]`。
 * - 声明（const / final / var / 带类型）、赋值、默认参数：`name = 值`；
 * - getter：`get name => 值;` / `get name { … return 值; … }`（每个 `return` 一个定义）；
 * - 函数 / 方法：`name(…) => 值;` / `name(…) { … return 值; … }`，记成 `name()`（实参是数据）。
 * `depth` 是所在的花括号深度（0 = 顶层，1 = 类 / mixin / 扩展成员），`owner` 是成员所在的
 * 类 / mixin / 扩展 / 枚举名（顶层与更深的局部是 null）。
 */
export function stringDefinitions(tokens) {
  const defs = [];
  let depth = 0;
  // 每层花括号是谁开的：类型声明体记类型名，其余 null。
  const owners = [];
  let pendingOwner = null;
  const ownerAt = () => (depth === 1 ? owners[0] : null);
  const bodyDefs = (name, at) => {
    // `=> 值;` 或 `{ … return 值; … }`
    if (isPunct(tokens[at], "=>")) {
      const end = expressionEnd(tokens, at + 1, false);
      defs.push({ name, depth, owner: ownerAt(), valueTokens: tokens.slice(at + 1, end) });
    } else if (isPunct(tokens[at], "{")) {
      const close = matchForward(tokens, at);
      for (let k = at + 1; k < close; k++) {
        if (isId(tokens[k]) && tokens[k].value === "return") {
          const end = expressionEnd(tokens, k + 1, false);
          if (end > k + 1) defs.push({ name, depth, owner: ownerAt(), valueTokens: tokens.slice(k + 1, end) });
        }
      }
    }
  };
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (isPunct(t, "{")) {
      owners.push(pendingOwner);
      pendingOwner = null;
      depth++;
    } else if (isPunct(t, "}")) {
      owners.pop();
      depth--;
    } else if (isPunct(t, ";")) pendingOwner = null;
    if (isId(t) && depth === 0 && ["class", "mixin", "enum", "extension"].includes(t.value) && isId(tokens[i + 1])) {
      // `extension type X(…)` 的名字在 type 后面；`extension on T` 没有名字。
      const name = tokens[i + 1].value === "type" && isId(tokens[i + 2]) ? tokens[i + 2].value : tokens[i + 1].value;
      pendingOwner = name === "on" ? null : name;
    }
    if (!isId(t) || isPunct(tokens[i - 1], ".") || isPunct(tokens[i - 1], "?.")) continue;
    if (isPunct(tokens[i + 1], "=")) {
      const end = expressionEnd(tokens, i + 2);
      defs.push({ name: t.value, depth, owner: ownerAt(), valueTokens: tokens.slice(i + 2, end) });
      continue;
    }
    if (isId(tokens[i - 1]) && tokens[i - 1].value === "get") {
      bodyDefs(t.value, i + 1);
      continue;
    }
    if (isPunct(tokens[i + 1], "(") && !NOT_FUNCTION_NAMES.has(t.value)) {
      const prev = tokens[i - 1];
      // 声明处：前面是返回类型（名字 / `>` / `?`）或成员起头，不是调用（调用前面是运算符 / `(` / `,` …）。
      const declared = prev === undefined || isId(prev) || isPunct(prev, ">") || isPunct(prev, "?") || isPunct(prev, ";") || isPunct(prev, "}") || isPunct(prev, "{");
      if (!declared || (isId(prev) && ["return", "await", "new", "const", "throw", "else", "in", "is", "as"].includes(prev.value))) continue;
      const close = matchForward(tokens, i + 1);
      let at = close + 1;
      while (isId(tokens[at]) && ["async", "sync"].includes(tokens[at].value)) at++;
      if (at > close + 1) continue; // async 函数返回 Future，不是字符串
      bodyDefs(`${t.value}()`, at);
    }
  }
  return defs;
}

/** 只看本文件定义的解析器（单文件用例、没有库上下文时）。 */
export function fileResolver(tokens) {
  const byName = groupByName(stringDefinitions(tokens));
  let resolve = null;
  resolve = definitionResolver(
    ({ prefix, cls }, name) => (prefix !== null ? [] : (byName.get(name) ?? []).filter((d) => cls === null || d.owner === cls)),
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

/** 定义的值整体是一个列表字面量。 */
const isListDef = (d) => listLiteralAt(d.valueTokens, 0)?.end === d.valueTokens.length;

/**
 * 解析器：`lookup({ prefix, cls }, name)` 给出候选定义（`prefix` 是 import 前缀，`cls` 是类名；
 * `obj.field` 是运行期值，不追），定义的值用 `resolverOf(def)`（定义所在库的解析器）求，名字之间的
 * 环按追不到算。
 * 返回的 `resolve` 带 `defined(name)`（有牵涉字符串的定义）与 `lists(name)`（列表字面量定义的
 * 按顺序拼接的结果与槽位，见 [elementValues]）。
 */
function definitionResolver(lookup, resolverOf) {
  const visiting = new Set();
  const definedVisiting = new Set();
  // `name` / `Class.name` / `prefix.name` / `prefix.Class.name`。
  const split = (qualified) => {
    const segments = qualified.split(".");
    const name = segments[segments.length - 1];
    const head = segments.slice(0, -1);
    if (head.length === 0) return { scope: { prefix: null, cls: null }, name };
    if (head.length === 1) {
      return { scope: isClassName(head[0]) ? { prefix: null, cls: head[0] } : { prefix: head[0], cls: null }, name };
    }
    return { scope: { prefix: head[0], cls: head[1] }, name };
  };
  // 同一库内每个限定名只查一次可见定义，四种求值结果分开记。
  // 查无定义时四种结果都已知；递归求值的环检测和溢出仍各自处理。
  const bindings = new Map();
  const empty = Object.freeze([]);
  const missing = { value: empty, defined: false, lists: empty, maps: empty };
  function binding(qualified) {
    const known = bindings.get(qualified);
    if (known !== undefined) return known;
    const { scope, name } = split(qualified);
    const defs = lookup(scope, name);
    const result = defs.length === 0 ? missing : { defs };
    bindings.set(qualified, result);
    return result;
  }
  // 名字 → 候选值；几个定义的候选并起来溢出时记 null，每次引用都抛 [CandidateOverflow]（引用处判红）。
  function resolve(qualified) {
    const entry = binding(qualified);
    if (entry.value !== undefined) {
      const known = entry.value;
      if (known === null) throw new CandidateOverflow();
      return known;
    }
    if (visiting.has(qualified)) return [];
    visiting.add(qualified);
    const values = [];
    for (const d of entry.defs) {
      if (isListDef(d)) continue;
      const e = evaluator(resolverOf(d)).exprValues(d.valueTokens, true);
      // 只认字符串值的定义：分支全是运行期值（`x ?? 0`）的不是字符串。
      if (e.foldable && e.str) values.push(e.values);
    }
    visiting.delete(qualified);
    let result = null;
    try {
      result = unionCandidates(values);
    } catch (e) {
      expectOverflow(e);
    }
    entry.value = result;
    if (result === null) throw new CandidateOverflow();
    return result;
  }
  resolve.defined = (qualified) => {
    const entry = binding(qualified);
    if (entry.defined !== undefined) return entry.defined;
    if (definedVisiting.has(qualified)) return false;
    definedVisiting.add(qualified);
    // 有定义在值位置上折叠不了（非严格口径求值红了）：引用它的地方不能当运行期数据。
    const result = entry.defs.some((d) => !isListDef(d) && !evaluator(resolverOf(d)).exprValues(d.valueTokens, false).foldable);
    definedVisiting.delete(qualified);
    entry.defined = result;
    return result;
  };
  resolve.lists = (qualified) => {
    const entry = binding(qualified);
    if (entry.lists !== undefined) return entry.lists;
    entry.lists = [];
    const out = [];
    for (const d of entry.defs) {
      const lit = listLiteralAt(d.valueTokens, 0);
      if (lit === null || lit.end !== d.valueTokens.length) continue;
      const els = evaluator(resolverOf(d)).elementValues(lit.elements);
      // 元素全是运行期值的列表不是字符串表，不算。
      if (els.foldable && els.elements.every((v) => v.length === 1 && v[0] === PLACEHOLDER)) continue;
      out.push(els);
    }
    entry.lists = out;
    return out;
  };
  resolve.maps = (qualified) => {
    const entry = binding(qualified);
    if (entry.maps !== undefined) return entry.maps;
    entry.maps = [];
    const out = [];
    for (const d of entry.defs) {
      const lit = mapLiteralAt(d.valueTokens, 0);
      if (lit === null || lit.end !== d.valueTokens.length) continue;
      const els = evaluator(resolverOf(d)).elementValues(lit.values.map((v) => (v.length > 0 ? v : [])));
      // 值全是运行期值的 map 不是字符串表，不算。
      if (els.foldable && els.elements.every((v) => v.length === 1 && v[0] === PLACEHOLDER)) continue;
      out.push(els);
    }
    entry.maps = out;
    return out;
  };
  return resolve;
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
 * 是 `package:<名>/` 的名字。别的包（仓库里的 `packages/*`、`third_party/*`）的文件记成
 * `@<包名>/<lib 相对路径>` 一并放进 `files`，`package:<别的包>/…` 的 import 就追得过去。
 * 同库（本文件 + part）任何深度的定义都算；import 来的库只取顶层与类成员（花括号深度 ≤ 1），
 * 并跟它的 export 链。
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

  source(path) {
    return this.cache("source", path, () => this.read(path));
  }

  tokens(path) {
    return this.cache("tokens", path, () => tokenizeDart(this.source(path)));
  }

  directivesOf(path) {
    return this.cache("directives", path, () => directives(this.tokens(path)));
  }

  /**
   * `from` 里写的 uri 指向索引里的哪个文件（追不到返回 null）。本包按 lib/ 相对路径记，别的包
   * 记成 `@<包名>/<lib 相对路径>`（`files` 里带上就能跨包追 const，见类注释）。
   */
  resolveUri(from, uri) {
    let target;
    const pkg = /^package:([^/]+)\/(.*)$/.exec(uri);
    if (pkg !== null) target = pkg[1] === this.packageName ? pkg[2] : `@${pkg[1]}/${pkg[2]}`;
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

  /** 库自己（主文件 + part）的全部定义，带上所在库，按名字分组。 */
  ownDefs(library) {
    return this.cache("own", library, () =>
      groupByName(this.unitsOf(library).flatMap((u) => stringDefinitions(this.tokens(u)).map((d) => ({ ...d, library })))),
    );
  }

  /** 库自己对外可见的定义（顶层与类成员），按名字分组。 */
  ownPublicDefs(library) {
    return this.cache("ownPublic", library, () => {
      const out = new Map();
      for (const [name, defs] of this.ownDefs(library)) {
        const visible = defs.filter((d) => d.depth <= 1);
        if (visible.length > 0) out.set(name, visible);
      }
      return out;
    });
  }

  /** 库与它 export 链上的库。 */
  exportClosure(library) {
    return this.cache("exports", library, () => {
      const seen = new Set();
      const visit = (lib) => {
        if (seen.has(lib)) return;
        seen.add(lib);
        for (const d of this.directivesOf(lib)) {
          if (d.kind !== "export") continue;
          const target = this.resolveUri(lib, d.uri);
          if (target !== null) visit(target);
        }
      };
      visit(library);
      return [...seen];
    });
  }

  /**
   * 库里名字的可见定义表 `[{ table, own }]`（一组按名字分组的表，查名字时逐表取，不合并——合并会让
   * 每个库各复制一份它 import 来的全部定义）：同库任何深度（`own`）+ 按前缀 import 来的库（跟
   * export 链）的公开定义。
   */
  visibleTables(library, prefix) {
    return this.cache(`visible:${prefix ?? ""}`, library, () => {
      const tables = [];
      if (prefix === null) tables.push({ table: this.ownDefs(library), own: true });
      const libs = new Set();
      for (const d of this.directivesOf(library)) {
        if (d.kind !== "import" || d.prefix !== prefix) continue;
        const target = this.resolveUri(library, d.uri);
        if (target !== null) for (const lib of this.exportClosure(target)) libs.add(lib);
      }
      for (const lib of libs) tables.push({ table: this.ownPublicDefs(lib), own: false });
      return tables;
    });
  }

  /**
   * 库的解析器（库内共用一份备忘）。按 Dart 的可见性取定义：`Class.name` 只取那个类的成员；裸名字
   * 取同库任何深度（类体里能直接用本类成员，局部变量按名撞上算宁多不漏）与 import 来的库的
   * **顶层**定义——别的库的类成员不带类名是看不见的（`Lapis.css` 不会被 `$css` 引用到）。
   */
  resolverOfLibrary(library) {
    return this.cache("resolver", library, () =>
      definitionResolver(
        ({ prefix, cls }, name) => {
          const defs = [];
          for (const { table, own } of this.visibleTables(library, prefix)) {
            for (const d of table.get(name) ?? []) {
              if (cls !== null ? d.owner === cls : own || d.depth === 0) defs.push(d);
            }
          }
          return defs;
        },
        (def) => this.resolverOfLibrary(def.library),
      ),
    );
  }


  /** `path` 里每段字符串表达式的值与折叠不了的拼接（名字按库上下文解析）。 */
  expressionsOf(path) {
    return dartStringExpressions(this.source(path), this.resolverOfLibrary(this.libraryOf(path)), this.tokens(path));
  }
}
