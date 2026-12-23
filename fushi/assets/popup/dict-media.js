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

/* BUG-6136：词典资源根的层级化 URL `image://dict/<词典名>/<相对路径>`（解析见 fushi_engine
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

/* BUG-6136：导入时被内联进 styles.css 的样式表（MDX 旁的散 css，弹窗给它加了作用域），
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

/* 词典 CSS 作用域化的结果**只由** (css, dictName, scopePrefix, theme) 决定——纯函数，
   同输入必同输出。但它的调用点是 createGlossarySection，即「每个词条的每个词典块」
   各调一次：N 条词条 × M 本词典就是 N×M 次把同一本词典那份（Yomitan 词典动辄几十 KB
   的）CSS 重新做一遍逐字符扫描（下面的 while 循环对空白字符是一个字符 push 一次数组）。
   查一次词就白烧几十上百遍完全相同的解析。
   这里按四元组做 memo：外层用 css 串本身分桶（内容变了自然落到新桶，无需失效钩子，
   也就不存在「换词典集后拿到旧作用域 CSS」的风险），内层用 dictName+scopePrefix。
   递归分支走未缓存的实现，避免把每个 at-block 的子串都塞进缓存。 */
const __dictCssCache = new Map();
// 桶数上限 = 同时活着的「带 styles.css 的词典」数。一次查词按「词条 × 词典」轮询全部词典的
// css，桶数一旦小于词典数就是逐次全 miss（LRU 对循环访问同样无解），所以上限必须明显
// 大于任何真实词典集；淘汰用 LRU（Map 保持插入序，命中即挪到队尾）只为换词典集时先
// 清最久没用的，而不是把还在用的一起清空。
const __dictCssCacheMaxBuckets = 256;

// BUG-6023：宿主决定词典配色。独立纯函数，沙箱也加载同一份实现。
// theme 为空时保留原文（特别是 Anki 导出，求值交给目标设备）。
function rewriteDictScheme(text, theme) {
    if (!theme) return text;
    return text.replace(/\(\s*prefers-color-scheme\s*:\s*(dark|light)\s*\)/gi,
        (_, value) => value.toLowerCase() === theme ? '(min-width:0px)' : '(min-width:1000000px)');
}

// 静态释义中的内联样式和 picture/source 都可带 media。只重写词典
// 生成的节点，热切换从原文重算，不能把首次生成的恒真/恒假当成原文。
const __dictInlineSources = new WeakMap();
function applyDictMediaTheme(node, theme, refresh) {
    let source = __dictInlineSources.get(node);
    if (!source) {
        if (refresh) return;
        const text = node.localName === 'style' ? node.textContent : '';
        const media = node.getAttribute ? node.getAttribute('media') : '';
        if (!/prefers-color-scheme/i.test(text) && !/prefers-color-scheme/i.test(media)) return;
        source = { text, media };
        __dictInlineSources.set(node, source);
    }
    if (source.text) {
        const text = rewriteDictScheme(source.text, theme);
        if (node.textContent !== text) node.textContent = text;
    }
    if (source.media) {
        const media = rewriteDictScheme(source.media, theme);
        if (node.getAttribute('media') !== media) node.setAttribute('media', media);
    }
}

function applyDictTreeTheme(root, theme, refresh = false) {
    root.querySelectorAll('style,[media]').forEach(node => applyDictMediaTheme(node, theme, refresh));
}

function hostedDictCss(css, dictName, theme, scopePrefix) {
    return dictName === null
        ? rewriteDictScheme(css, theme)
        : constructDictCss(css, dictName, scopePrefix, theme);
}

function constructDictCss(css, dictName, scopePrefix, theme) {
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
    const key = JSON.stringify([dictName || '', scopePrefix || '', theme || '']);
    let out = byScope.get(key);
    if (out === undefined) {
        out = constructDictCssUncached(rewriteDictScheme(css, theme), dictName, scopePrefix, theme);
        byScope.set(key, out);
    }
    return out;
}

function constructDictCssUncached(css, dictName, scopePrefix, theme) {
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
                parts.push(constructDictCssUncached(atBlockContent, dictName, scopePrefix, theme));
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
            // html 在词典块外（扩展里甚至在 shadow root 外）。把宿主条件
            // 折到当前词典前缀上，保留原条件的 specificity 与作用范围。
            const host = theme && trimmed.match(/^(?:html|:root)\[data-theme\s*=\s*["']?(dark|light)["']?\]/i);
            if (host) {
                const condition = host[1].toLowerCase() === theme ? ':is(*,' + host[0] + ')' : ':not(*)';
                return prefix + condition + trimmed.slice(host[0].length);
            }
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
            if (nestedRules) parts.push(constructDictCssUncached(nestedRules, dictName, scopePrefix, theme));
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
        // 经 popup.js 的能力闸门发（window.__fushiPopupBridge）：宿主没声明的方法不发。
        if (window.__fushiPopupBridge && typeof window.flutter_inappwebview?.callHandler === 'function') {
            window.__fushiPopupBridge.callHandler('reportJsError', {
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
        if (window.__fushiPopupBridge && typeof window.flutter_inappwebview?.callHandler === 'function') {
            const reply = await window.__fushiPopupBridge.callHandler('getDictAsset', { dictionary: dictName, path });
            if (typeof reply === 'string' && reply.length) source = reply;
        }
    } catch (_) {
        source = null;
    }
    __dictAssetCache.set(key, source);
    return source;
}

/* ---------------------------------------------------------------------------
   沙箱 srcdoc 的媒体内联（BUG-6132）。

   Windows 上 sandbox="allow-scripts"（无 allow-same-origin）的 frame 跑在独立渲染进程里，
   这个进程**启动期**发出的 image:// / dictmedia:// 请求到不了宿主的 WebResourceRequested
   （WebView2 Runtime 158 实测，_22 过滤器也只覆盖启动之后）——词条里的图、样式表一开始
   就裂。所以和浏览器扩展同一条路（扩展分叉的同名函数）：父页面经桥把字节取回，<img>
   换成 data: URL，<link> 换成 <style>，样式表里的相对 url()（字体、背景图）按**样式表
   自身的路径**解析后同样内联；整串再交给沙箱。其余 CSS 文本——释义里的 <style>、style
   属性、注入沙箱 head 的词典 styles.css——里的 url() 也一样：沙箱以词典资源根为
   <base href>（BUG-6136），相对引用按词典根解析，不内联就是启动期的 image:// 请求。
   字节与 WebView 拦截同一个 Dart 出口
   （getDictAsset 的 url 请求，含 SVG ink 着色）。

   单文件超过 __dictInlineFileMaxBytes、或这一份 srcdoc 的内联总量超过
   __dictInlineEntryMaxBytes 的，保留原 URL（启动后才发的请求 _22 过滤器能接住）。
   音频 / 视频不内联：它们不在这里改写（只认 <img> 与样式表），也不该整份塞进文档。
--------------------------------------------------------------------------- */

const __dictInlineFileMaxBytes = 1024 * 1024;
const __dictInlineEntryMaxBytes = 6 * 1024 * 1024;
// 跨词条的取回缓存（URL → Promise<{ mime, data, size } | { tooLarge, size } | null>）：
// 同一本词典的图标 / 样式表在一次查词的每个词条里都会再出现。按原始字节数封顶、LRU 淘汰。
const __dictInlineCache = new Map();
const __dictInlineCacheMaxBytes = 24 * 1024 * 1024;
let __dictInlineCacheBytes = 0;

function __dictInlineCacheTouch(url, entry) {
    __dictInlineCache.delete(url);
    __dictInlineCache.set(url, entry);
}

function __dictInlineCacheAdmit(url, entry, size) {
    __dictInlineCacheBytes += size;
    entry.size = size;
    while (__dictInlineCacheBytes > __dictInlineCacheMaxBytes && __dictInlineCache.size > 1) {
        const [oldestUrl, oldest] = __dictInlineCache.entries().next().value;
        if (oldest === entry) break;
        __dictInlineCache.delete(oldestUrl);
        __dictInlineCacheBytes -= oldest.size || 0;
    }
}

// 取一条词典媒体 URL 的字节（base64）。取不到回 null，超单文件上限回 { tooLarge }。
// 失败不进缓存（下次渲染再试），超限进缓存（大小不会变）。
function fetchDictMediaInline(url) {
    const cached = __dictInlineCache.get(url);
    if (cached) {
        __dictInlineCacheTouch(url, cached);
        return cached.promise;
    }
    const entry = { promise: null, size: 0 };
    entry.promise = (async () => {
        let reply = null;
        try {
            if (window.__fushiPopupBridge && typeof window.flutter_inappwebview?.callHandler === 'function') {
                reply = await window.__fushiPopupBridge.callHandler('getDictAsset', { url, maxBytes: __dictInlineFileMaxBytes });
            }
        } catch (_) {
            reply = null;
        }
        let result = null;
        if (reply && reply.tooLarge === true) {
            result = { tooLarge: true };
        } else if (reply && typeof reply.mime === 'string' && typeof reply.data === 'string') {
            result = { mime: reply.mime, data: reply.data, size: Math.floor(reply.data.length * 3 / 4) };
        }
        if (result === null) {
            if (__dictInlineCache.get(url) === entry) __dictInlineCache.delete(url);
        } else {
            __dictInlineCacheAdmit(url, entry, result.size || 0);
        }
        return result;
    })();
    __dictInlineCache.set(url, entry);
    return entry.promise;
}

// 样式表 url() 里的相对引用 → 词典内路径（按样式表所在目录解析，`/` 开头从词典根算；
// `..` 到根为止）。外部 scheme、协议相对、片段引用、data: 不动，回 null。
// 与 <img src> 的改写同口径：不做百分号解码，?/# 之后丢掉。
function resolveDictCssRef(ref, stylesheetPath) {
    const trimmed = `${ref}`.trim();
    if (!trimmed || /^(?:[a-z][a-z0-9+.-]*:|\/\/|#)/i.test(trimmed)) return null;
    const segments = trimmed.startsWith('/') || trimmed.startsWith('\\')
        ? [] : normalizeDictMediaPath(stylesheetPath).split('/').slice(0, -1);
    for (const segment of trimmed.replace(/[?#].*$/, '').replace(/\\/g, '/').split('/')) {
        if (!segment || segment === '.') continue;
        if (segment === '..') {
            segments.pop();
            continue;
        }
        segments.push(segment);
    }
    return segments.length ? segments.join('/') : null;
}

function __dictInlineDataUrl(result) {
    return `data:${result.mime};base64,${result.data}`;
}

// 样式表字节 → 文本。<link> 加载时浏览器认 BOM 与开头的 @charset（日文词典的 Shift_JIS
// 样式表），内联成 <style> 后就只剩文档编码，所以这里照同样的顺序先解码。
function __dictInlineDecodeText(base64) {
    const binary = atob(base64);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    const head = /^@charset\s+["]([^"]+)["]/i.exec(binary.slice(0, 128));
    if (head && !(bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF)) {
        try {
            return new TextDecoder(head[1]).decode(bytes);
        } catch (_) { /* 不认识的编码名：按 UTF-8 */ }
    }
    return new TextDecoder('utf-8').decode(bytes);
}

const __dictCssUrlRe = /url\(\s*(['"]?)([^'")]*)\1\s*\)/gi;

// 一份 srcdoc 的内联预算：词典 styles.css（fushiDictSandboxInlineCss）与正文里的媒体
// （fushiDictSandboxInlineMedia）共用一份，按文档序记账（head 里的 styles.css 在前）。
function fushiDictInlineBudget() {
    return { remaining: __dictInlineEntryMaxBytes };
}

// 记一笔账：取到了、没超单文件上限、也没超这份 srcdoc 的余量才内联。
function __dictInlineTake(budget, result) {
    if (!result || result.tooLarge || result.size > budget.remaining) return false;
    budget.remaining -= result.size;
    return true;
}

// CSS 文本里一处 url() 引用 → getDictAsset 认的词典媒体 URL：相对引用按 [basePath]（样式表
// 自身的路径；<style> 文本、style 属性、词典 styles.css 取空串，即词典根——沙箱的
// <base href> 也是词典资源根）解析；已经是 image:// 的原样取。其余（外部 scheme、data:、
// 片段）回 null，不动。
function __dictCssRefUrl(ref, basePath, dictName) {
    const trimmed = `${ref}`.trim();
    if (/^image:/i.test(trimmed)) return trimmed;
    const path = resolveDictCssRef(trimmed, basePath);
    return path === null ? null
        : `image://?dictionary=${encodeURIComponent(dictName)}&path=${encodeURIComponent(path)}`;
}

const __dictFontFaceRe = /@font-face\s*\{[^}]*\}/gi;

// 一份正文连同它的样式表用到了哪些字、提到了哪些字体名。[cssTexts] 里的 @font-face 是声明，
// 不算提到；content 里的转义（\25b6）与正文实体都按解码后的字算。
//
// 物書堂的样式表是全书一份，几千条规则里每种字体都有人提到，但一条词条只用得上几条：所以按
// 规则的选择器在正文里有没有命中来算。带脚本的正文会自己增删节点与 class，选择器说明不了
// 什么，整份样式表都算。
function __dictFontUsage(root, html, cssTexts) {
    const css = cssTexts.join('\n').replace(__dictFontFaceRe, '').replace(/\/\*[\s\S]*?\*\//g, '');
    const chars = new Set();
    const addText = (text) => {
        for (const ch of text) chars.add(ch.codePointAt(0));
        // CSS 转义（\2315）与 HTML 里没解码的写法都按码点补上。
        for (const match of text.matchAll(/\\([0-9a-f]{1,6})/gi)) chars.add(parseInt(match[1], 16));
    };
    addText(root.textContent);
    // 词典脚本可能再写进来的字：脚本里写着的也算。
    if (/<script\b/i.test(html)) addText(html);
    const names = [html];
    for (const rule of css.matchAll(/([^{};]*)\{([^{}]*)\}/g)) {
        const body = rule[2];
        const styled = /font|--/i.test(body);
        const generated = /content\s*:/i.test(body);
        if (!styled && !generated) continue;
        if (!__dictSelectorMatches(root, rule[1].trim())) continue;
        if (styled) names.push(body);
        if (generated) for (const content of body.matchAll(/content\s*:([^;]*)/gi)) addText(content[1]);
    }
    return { chars: [...chars], names: names.join('\n').toLowerCase() };
}

// 选择器在正文里有没有命中。伪元素 / 交互状态去掉再问（问的是「可能用到」）；指到 html / body
// 的、解析不了的一律当命中。
function __dictSelectorMatches(root, selector) {
    if (!selector || /(^|[^\w-])(html|body|:root|:host)(?![\w-])/i.test(selector)) return true;
    const plain = selector
        .replace(/::[\w-]+(\([^)]*\))?/g, '')
        .replace(/:(before|after|first-letter|first-line|hover|focus|focus-visible|focus-within|active|visited|link|any-link|target|checked)(?![\w-])/gi, '')
        .replace(/\s*([,)])/g, '$1')
        .replace(/(^|[,>+~(])\s*(?=$|[,)])/g, '$1*');
    try {
        return root.querySelector(plain) !== null;
    } catch (_) {
        return true;
    }
}

// 这条 @font-face 会不会被用到：字体名有人提到，且 unicode-range（没写 = 全部）里有用到的字。
// 物書堂的 MDX 把字体按字切成几百个文件，一条词条只用得上其中几个；全内联进去，每个词条框
// 要多背几 MB，还会把预算吃光，轮不到真正要用的那几个。
function __dictFontFaceUsed(face, usage) {
    const family = /font-family\s*:\s*(?:"([^"]*)"|'([^']*)'|([^;}]*))/i.exec(face);
    const name = family ? (family[1] ?? family[2] ?? family[3]).trim().toLowerCase() : '';
    if (name && !usage.names.includes(name)) return false;
    const range = /unicode-range\s*:\s*([^;}]*)/i.exec(face);
    if (!range) return true;
    const spans = [];
    for (const part of range[1].split(',')) {
        const span = /^\s*u\+([0-9a-f?]+)(?:-([0-9a-f]+))?\s*$/i.exec(part);
        if (!span) return true;
        spans.push([parseInt(span[1].replace(/\?/g, '0'), 16),
            parseInt(span[2] ?? span[1].replace(/\?/g, 'f'), 16)]);
    }
    return usage.chars.some((ch) => spans.some(([from, to]) => ch >= from && ch <= to));
}

// 把一段 CSS 文本里的词典内 url()（字体、背景图）取回、内联成 data:。超预算 / 取不到的换成
// 能解析的 image:// 绝对 URL（相对路径在 srcdoc 里无处可解）。
// [usage]（__dictFontUsage）给了的话，用不到的 @font-face 也只换成绝对 URL、不取回。
async function __dictInlineCssText(css, basePath, dictName, budget, usage = null) {
    const refs = new Map();
    const unused = [];
    if (usage) {
        for (const match of `${css}`.matchAll(__dictFontFaceRe)) {
            if (!__dictFontFaceUsed(match[0], usage)) unused.push([match.index, match.index + match[0].length]);
        }
    }
    // 两份区间都按出现顺序，一起往前走。
    let at = 0;
    const isUnused = (index) => {
        while (at < unused.length && unused[at][1] <= index) at += 1;
        return at < unused.length && unused[at][0] <= index;
    };
    const wanted = new Set();
    for (const match of `${css}`.matchAll(__dictCssUrlRe)) {
        if (!refs.has(match[2])) refs.set(match[2], __dictCssRefUrl(match[2], basePath, dictName));
        const url = refs.get(match[2]);
        if (url !== null && !isUnused(match.index)) wanted.add(url);
    }
    if (!refs.size) return `${css}`;
    const urls = [...wanted];
    const fetched = new Map(await Promise.all(urls.map(async (url) => [url, await fetchDictMediaInline(url)])));
    at = 0;
    return `${css}`.replace(__dictCssUrlRe, (match, quote, ref, index) => {
        const url = refs.get(ref);
        if (!url) return match;
        if (isUnused(index)) return `url("${url}")`;
        const result = fetched.get(url);
        return `url("${__dictInlineTake(budget, result) ? __dictInlineDataUrl(result) : url}")`;
    });
}

// 文本进 <style> 后再序列化是原样输出：`</style` 会在沙箱里重新解析时提前闭合。
function __dictInlineStyleText(css) {
    return `${css}`.replace(/<\/style/gi, '<\\/style');
}

// 词典 styles.css（popup.js 的 __dictSandboxDocument 注入沙箱 head）里的 url() 同样内联：
// 沙箱以词典资源根为 <base href>，相对引用会变成启动期的 image:// 请求，Windows 上收不到。
// [html] 是它要配的正文：样式表全书共用，只取回这条正文用得上的字体（__dictFontUsage）。
function fushiDictSandboxInlineCss(css, dictName, budget, html = '') {
    let usage = null;
    if (/@font-face/i.test(css)) {
        const template = document.createElement('template');
        template.innerHTML = `${html}`;
        const root = template.content;
        usage = __dictFontUsage(root, `${html}`,
            [css, ...[...root.querySelectorAll('style')].map((style) => style.textContent)]);
    }
    return __dictInlineCssText(css, '', dictName, budget, usage);
}

// [dictCss]：同一个沙箱里的词典 styles.css，它的规则也可能用到这里定义的字体。
async function fushiDictSandboxInlineMedia(html, dictName, budget = fushiDictInlineBudget(), dictCss = '') {
    const source = `${html}`;
    if (!/(?:image|dictmedia):\/\/|url\(/i.test(source)) return source;
    const template = document.createElement('template');
    template.innerHTML = source;
    const root = template.content;
    // 预算按文档序记账（同一个 URL 出现几次就进几份 srcdoc，就记几份），取回全部并发。
    const take = (result) => __dictInlineTake(budget, result);

    const links = [...root.querySelectorAll('link[href^="dictmedia:"]')];
    const images = [...root.querySelectorAll('img[src^="image:"]')];
    // 释义自带的 CSS 文本（<style> 元素、style 属性）：相对 url() 按词典根解析。在下面把
    // <link> 换成 <style> 之前收集，换出来的那些已按样式表自己的路径处理过。
    const styles = [...root.querySelectorAll('style')];
    const styled = [...root.querySelectorAll('[style]')];
    const linkResults = await Promise.all(links.map((link) => fetchDictMediaInline(link.getAttribute('href'))));
    const imageResults = Promise.all(images.map((img) => fetchDictMediaInline(img.getAttribute('src'))));

    // 样式表先记账（版式靠它），文本里的相对 url() 解析出来一并取回。
    const sheets = [];
    links.forEach((link, index) => {
        const result = linkResults[index];
        if (!take(result)) return;
        let stylesheetPath = '';
        try {
            stylesheetPath = decodeURIComponent(/^dictmedia:\/\/([^?#/]*)/i.exec(link.getAttribute('href'))[1]);
        } catch (_) {
            return;
        }
        sheets.push({ link, css: stripDictCssRemoteRefs(__dictInlineDecodeText(result.data)), stylesheetPath });
    });
    const imageFetched = await imageResults;
    images.forEach((img, index) => {
        const result = imageFetched[index];
        if (take(result)) img.setAttribute('src', __dictInlineDataUrl(result));
    });
    const usage = __dictFontUsage(root, source,
        [dictCss, ...sheets.map((sheet) => sheet.css), ...styles.map((style) => style.textContent)]);
    for (const sheet of sheets) {
        const css = await __dictInlineCssText(sheet.css, sheet.stylesheetPath, dictName, budget, usage);
        const style = template.ownerDocument.createElement('style');
        style.textContent = __dictInlineStyleText(css);
        sheet.link.replaceWith(style);
    }
    for (const style of styles) {
        style.textContent = __dictInlineStyleText(
            await __dictInlineCssText(style.textContent, '', dictName, budget, usage));
    }
    for (const element of styled) {
        element.setAttribute('style',
            await __dictInlineCssText(element.getAttribute('style'), '', dictName, budget));
    }
    return template.innerHTML;
}
