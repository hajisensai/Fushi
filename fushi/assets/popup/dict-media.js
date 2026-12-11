function normalizeDictMediaPath(raw) {
    return `${raw}`.trim().replace(/\\/g, '/').replace(/^(?:\.\/|\/)+/, '');
}

/* 拍板台 design-popup-svg-mono-tint：词典单色 SVG 外字按当前文字色着色。<img> 里的 SVG 改不了
   fill，CSS mask-image 又会因 image:// 跨源被拦（BUG-5901），所以着色交给宿主：页面在 .svg 的
   媒体 URL 上带 ink=<rrggbb>，宿主取字节时判定 SVG 是否单色，单色的换成 ink，多色的原样返回
   （Dart 单一出口 DictionaryMediaRequest.finish / 扩展端点同一个 inkDictionaryMedia）。
   ink 取弹窗词条容器的计算文字色，每次渲染算一次（renderPopup / updatePopupIncremental 清缓存）：
   逐张图读 getComputedStyle 会在插 DOM 的间隙反复触发样式重算。 */
function fushiCssColorToInk(css) {
    const m = /^rgba?\(\s*([\d.]+)[\s,]+([\d.]+)[\s,]+([\d.]+)/i.exec(`${css || ''}`.trim());
    if (!m) return '';
    return [m[1], m[2], m[3]]
        .map((c) => Math.max(0, Math.min(255, Math.round(Number(c)))).toString(16).padStart(2, '0'))
        .join('');
}

function fushiDictMediaInk() {
    if (typeof window === 'undefined') return '';
    const cached = window.__fushiDictMediaInkCache;
    if (typeof cached === 'string') return cached;
    let ink = '';
    try {
        const el = (typeof __fushiContainer === 'function' && __fushiContainer()) || document.documentElement;
        ink = fushiCssColorToInk(getComputedStyle(el).color);
    } catch (_) {
        ink = '';
    }
    window.__fushiDictMediaInkCache = ink;
    return ink;
}

function fushiResetDictMediaInk() {
    if (typeof window !== 'undefined') window.__fushiDictMediaInkCache = undefined;
}

function dictMediaInkQuery(normalizedPath) {
    if (!/\.svg$/i.test(normalizedPath)) return '';
    const ink = fushiDictMediaInk();
    return ink ? `&ink=${ink}` : '';
}

function rewriteDictionaryMediaPath(rawPath, dictName) {
    const trimmed = `${rawPath}`.trim();
    if (!trimmed || /^(?:[a-z][a-z0-9+.-]*:|\/\/|#)/i.test(trimmed)) {
        return null;
    }
    const normalized = normalizeDictMediaPath(rawPath);
    return `image://?dictionary=${encodeURIComponent(dictName)}&path=${encodeURIComponent(normalized)}${dictMediaInkQuery(normalized)}`;
}

/* BUG-6052：词典资源根的层级化 URL `image://dict/<词典名>/<相对路径>`（解析见 fushi_engine
   parseDictionaryMediaUrl / kDictionaryResourceHost）。沙箱文档以它为 <base href>，词典脚本的
   src 也指向它：脚本拿到真实的 document.currentScript.src，再用相对路径加载同包资源（MDX 阅读器
   的通行做法，GoldenDict 是 bres://<词典>/）时仍落在同一本词典里。扁平的
   `image://?dictionary=&path=` 把词典名放在 query 里，相对解析会把它丢掉。 */
function dictResourceBaseUrl(dictName) {
    return `image://dict/${encodeURIComponent(dictName)}/`;
}

function dictResourceUrl(rawPath, dictName) {
    const trimmed = `${rawPath}`.trim();
    if (!trimmed || /^(?:[a-z][a-z0-9+.-]*:|\/\/|#)/i.test(trimmed)) {
        return null;
    }
    // MDD 里的资源名不带 query / fragment（`foo.js?v=2` 取的是 foo.js）。
    const normalized = normalizeDictMediaPath(trimmed.replace(/[?#][\s\S]*$/, ''));
    if (!normalized) return null;
    return dictResourceBaseUrl(dictName) + normalized.split('/').map(encodeURIComponent).join('/');
}

/* BUG-6052：导入时被内联进 styles.css 的样式表（MDX 旁的散 css，弹窗给它加了作用域），
   原生导入在 styles.css 第一行写 `/* fushi-inlined-stylesheets: ["style.css"] *\/`（名字按
   normalizeDictMediaPath 规范化、JSON 里的 `/` 写成 `\/`）。这些样式已经生效，媒体库里也
   没有它们，释义里指向它们的 <link> 再去取只会 404——改写链接时直接丢掉。没有标记（导入
   未内联任何样式表）就什么都不跳过。 */
const DICT_INLINED_STYLESHEETS_RE = /^\/\* fushi-inlined-stylesheets: (\[.*?\]) \*\//;
const __dictInlinedStylesheetsCache = new Map();

function dictInlinedStylesheets(css) {
    const text = typeof css === 'string' ? css : '';
    const cached = __dictInlinedStylesheetsCache.get(text);
    if (cached) return cached;
    const names = new Set();
    const match = DICT_INLINED_STYLESHEETS_RE.exec(text);
    if (match) {
        try {
            const list = JSON.parse(match[1]);
            if (Array.isArray(list)) {
                for (const name of list) {
                    if (typeof name === 'string') names.add(normalizeDictMediaPath(name).toLowerCase());
                }
            }
        } catch (_) { /* 标记坏了就当没有，照旧取 */ }
    }
    if (__dictInlinedStylesheetsCache.size >= 64) __dictInlinedStylesheetsCache.clear();
    __dictInlinedStylesheetsCache.set(text, names);
    return names;
}

// [href] 指向的样式表是否已经内联进了 [dictName] 的 styles.css（[css] 缺省取 window.dictionaryStyles）。
function dictStylesheetIsInlined(href, dictName, css) {
    const sheet = css !== undefined ? css
        : (typeof window !== 'undefined' && window.dictionaryStyles ? window.dictionaryStyles[dictName] : '');
    const names = dictInlinedStylesheets(sheet);
    if (!names.size) return false;
    return names.has(normalizeDictMediaPath(`${href}`.replace(/[?#][\s\S]*$/, '')).toLowerCase());
}

function rewriteDictLinks(html, dictName, dictCss) {
    return html.replace(/<link[^>]*href=['"]([^'"]+)['"][^>]*>/gi, (match, href) => {
        if (dictStylesheetIsInlined(href, dictName, dictCss)) return '';
        const normalized = normalizeDictMediaPath(href);
        return `<link rel="stylesheet" href="dictmedia://${encodeURIComponent(normalized)}?dictionary=${encodeURIComponent(dictName)}">`;
    }).replace(/<img\b[^>]*\bsrc=(['"])([^'"]+)\1[^>]*>/gi, (match, quote, src) => {
        const rewritten = rewriteDictionaryMediaPath(src, dictName);
        if (rewritten === null) {
            return match;
        }
        return match.replace(/\bsrc=(['"])([^'"]+)\1/i, `src=${quote}${rewritten}${quote}`);
    });
}

/* rewriteDictLinks 的 DOM 版（BUG-3762）：在已净化的惰性 DOM（<template> 内容）上直接改写，
   调用方再 importNode 挂进文档。不能回到「改字符串 → innerHTML 再解析」：两次解析的上下文
   不同，`<math><mtext><table><mglyph><style><img onerror>` 这类结构会在第二次解析时复活脚本。 */
function rewriteDictLinksInTree(root, dictName) {
    root.querySelectorAll('link[href]').forEach((link) => {
        if (dictStylesheetIsInlined(link.getAttribute('href'), dictName)) {
            link.remove();
            return;
        }
        const normalized = normalizeDictMediaPath(link.getAttribute('href'));
        const stylesheet = link.ownerDocument.createElement('link');
        stylesheet.setAttribute('rel', 'stylesheet');
        stylesheet.setAttribute('href',
            `dictmedia://${encodeURIComponent(normalized)}?dictionary=${encodeURIComponent(dictName)}`);
        link.replaceWith(stylesheet);
    });
    root.querySelectorAll('img[src]').forEach((img) => {
        const rewritten = rewriteDictionaryMediaPath(img.getAttribute('src'), dictName);
        if (rewritten !== null) img.setAttribute('src', rewritten);
    });
}

/* 词典 CSS 作用域化的结果**只由** (css, dictName, scopePrefix) 决定——纯函数，
   同输入必同输出。但它的调用点是 createGlossarySection，即「每个词条的每个词典块」
   各调一次：N 条词条 × M 本词典就是 N×M 次把同一本词典那份（Yomitan 词典动辄几十 KB
   的）CSS 重新做一遍逐字符扫描（下面的 while 循环对空白字符是一个字符 push 一次数组）。
   查一次词就白烧几十上百遍完全相同的解析。
   这里按三元组做 memo：外层用 css 串本身分桶（内容变了自然落到新桶，无需失效钩子，
   也就不存在「换词典集后拿到旧作用域 CSS」的风险），内层用 dictName+scopePrefix。
   递归分支走未缓存的实现，避免把每个 at-block 的子串都塞进缓存。 */
const __dictCssCache = new Map();
// 桶数上限 = 同时活着的「带 styles.css 的词典」数。一次查词按「词条 × 词典」轮询全部词典的
// css，桶数一旦小于词典数就是逐次全 miss（LRU 对循环访问同样无解），所以上限必须明显
// 大于任何真实词典集；淘汰用 LRU（Map 保持插入序，命中即挪到队尾）只为换词典集时先
// 清最久没用的，而不是把还在用的一起清空。
const __dictCssCacheMaxBuckets = 256;

function constructDictCss(css, dictName, scopePrefix) {
    if (!css) return '';
    let byScope = __dictCssCache.get(css);
    if (byScope === undefined) {
        // 词典集切换/重新导入会带来新的 css 串；给桶数封顶，别让缓存无界增长。
        if (__dictCssCache.size >= __dictCssCacheMaxBuckets) {
            __dictCssCache.delete(__dictCssCache.keys().next().value);
        }
        byScope = new Map();
    } else {
        __dictCssCache.delete(css); // 命中：挪到队尾（最近使用）
    }
    __dictCssCache.set(css, byScope);
    const key = JSON.stringify([dictName || '', scopePrefix || '']);
    let out = byScope.get(key);
    if (out === undefined) {
        out = constructDictCssUncached(css, dictName, scopePrefix);
        byScope.set(key, out);
    }
    return out;
}

function constructDictCssUncached(css, dictName, scopePrefix) {
    if (!css) return '';
    const prefix = scopePrefix || `[data-dictionary="${dictName}"]`;
    const parts = [];
    let i = 0;
    while (i < css.length) {
        while (i < css.length && /\s/.test(css[i])) {
            parts.push(css[i++]);
        }
        if (css.slice(i, i + 2) === '/*') {
            const end = css.indexOf('*/', i + 2);
            if (end === -1) break;
            parts.push(css.slice(i, end + 2));
            i = end + 2;
            continue;
        }
        const bracePos = css.indexOf('{', i);
        const semiPos = css.indexOf(';', i);
        // Statement at-rules (`@import`, `@charset`, `@namespace`, `@layer a, b;`)
        // terminate with `;` before any block — pass them through verbatim; they
        // carry no selector that could (or should) be scoped.
        if (semiPos !== -1 && (bracePos === -1 || semiPos < bracePos)) {
            const statement = css.slice(i, semiPos + 1);
            if (statement.trimStart().startsWith('@')) {
                parts.push(statement);
                i = semiPos + 1;
                continue;
            }
        }
        if (bracePos === -1) break;
        const selectorPart = css.slice(i, bracePos);
        const selectorPrelude = selectorPart.trim();
        // Block at-rules need their prelude preserved unscoped. Two families:
        //  - Conditional groups (`@media`/`@supports`/`@container`/`@layer`/`@scope`)
        //    wrap nested STYLE RULES, so their inner rules must still be scoped.
        //  - Other at-rules (`@font-face`/`@keyframes`/`@page`/`@font-feature-values`/...)
        //    contain declarations or keyframe-selectors that must NOT be prefixed.
        const atRuleMatch = selectorPrelude.match(/^@([a-z-]+)/i);
        if (atRuleMatch) {
            const atName = atRuleMatch[1].toLowerCase();
            const isConditionalGroup =
                atName === 'media' ||
                atName === 'supports' ||
                atName === 'container' ||
                atName === 'layer' ||
                atName === 'scope';
            // Capture the at-rule's own block so we can decide per-family.
            i = bracePos + 1;
            let atDepth = 1;
            const atBlockStart = i;
            while (i < css.length && atDepth > 0) {
                if (css[i] === '{') atDepth++;
                else if (css[i] === '}') atDepth--;
                i++;
            }
            const atBlockContent = css.slice(atBlockStart, i - 1);
            parts.push(selectorPart, ' {');
            if (isConditionalGroup) {
                // Recurse so inner style rules get the prefix; the prelude stays raw.
                parts.push(constructDictCssUncached(atBlockContent, dictName, scopePrefix));
            } else {
                // @font-face / @keyframes / @page: body is declarations or
                // keyframe selectors — emit verbatim, never prefixed.
                parts.push(atBlockContent);
            }
            parts.push('}');
            continue;
        }
        const selectors = selectorPart.split(',').map(s => {
            const trimmed = s.trim();
            if (!trimmed) return '';
            if (trimmed.startsWith('&')) return s;
            return `${prefix} ${trimmed}`;
        });
        parts.push(selectors.join(', '), ' {');
        i = bracePos + 1;
        let depth = 1;
        let blockStart = i;
        while (i < css.length && depth > 0) {
            if (css[i] === '{') depth++;
            else if (css[i] === '}') depth--;
            i++;
        }
        const blockContent = css.slice(blockStart, i - 1);
        if (blockContent.includes('{')) {
            let pos = 0;
            let properties = '';
            let nestedRules = '';
            while (pos < blockContent.length) {
                while (pos < blockContent.length && /\s/.test(blockContent[pos])) pos++;
                if (pos >= blockContent.length) break;
                let nextSemi = blockContent.indexOf(';', pos);
                let nextBrace = blockContent.indexOf('{', pos);
                if (nextBrace !== -1 && (nextSemi === -1 || nextBrace < nextSemi)) {
                    let nestedDepth = 1;
                    let nestedEnd = nextBrace + 1;
                    while (nestedEnd < blockContent.length && nestedDepth > 0) {
                        if (blockContent[nestedEnd] === '{') nestedDepth++;
                        else if (blockContent[nestedEnd] === '}') nestedDepth--;
                        nestedEnd++;
                    }
                    nestedRules += blockContent.slice(pos, nestedEnd);
                    pos = nestedEnd;
                } else if (nextSemi !== -1) {
                    properties += blockContent.slice(pos, nextSemi + 1);
                    pos = nextSemi + 1;
                } else {
                    properties += blockContent.slice(pos);
                    break;
                }
            }
            parts.push(properties);
            if (nestedRules) parts.push(constructDictCssUncached(nestedRules, dictName, scopePrefix));
        } else {
            parts.push(blockContent);
        }
        parts.push('}');
    }
    return parts.join('');
}

/* ---------------------------------------------------------------------------
   词典自带脚本（MDX 的 <script>：NLT 的頻度条形图、OALDPEX 的配置界面……）。

   这些脚本**只在沙箱 iframe 里跑**（popup.js 的 mountDictScriptSandbox，BUG-3762）：
   曾经在主文档里用 Function 构造器执行、window 代理回落真 window，词典脚本因此能直接
   调原生桥改写用户的 Anki 卡片。沙箱里没有桥，外链脚本的源码由父页面经下面的
   fetchDictAsset 取回再内联进 srcdoc；源码按需取并缓存，不随每次查词注入（同样是
   210KB 起步的量，内联进每次弹窗就是 BUG-1868 那条老路）。
--------------------------------------------------------------------------- */

const __dictAssetCache = new Map();      // JSON.stringify([dict, path]) -> 源码字符串 / null

function reportDictScriptError(dictName, label, error) {
    try {
        const bridge = window.flutter_inappwebview;
        if (bridge && typeof bridge.callHandler === 'function') {
            bridge.callHandler('reportJsError', {
                source: 'dictScript',
                message: `[${dictName}] ${label}: ${error && error.message ? error.message : error}`,
                stack: error && error.stack ? String(error.stack) : '',
            });
        }
    } catch (_) { /* 诊断失败不能反过来毁掉渲染 */ }
}

/* 取一份词典资源的文本。native 侧已把 .mdd 里的文件和 .mdx 旁边的散文件收进同一个
   媒体库，所以这里只有一条按名取的通道。词典引用了但根本不存在的脚本（OALDPEX 的
   oaldpex_img.js 等在包里就是缺的）返回 null，与浏览器 404 后继续跑其余脚本一致。 */
async function fetchDictAsset(dictName, path) {
    const key = JSON.stringify([dictName, path]);
    if (__dictAssetCache.has(key)) return __dictAssetCache.get(key);
    let source = null;
    try {
        const bridge = window.flutter_inappwebview;
        if (bridge && typeof bridge.callHandler === 'function') {
            const reply = await bridge.callHandler('getDictAsset', { dictionary: dictName, path });
            if (typeof reply === 'string' && reply.length) source = reply;
        }
    } catch (_) {
        source = null;
    }
    __dictAssetCache.set(key, source);
    return source;
}
