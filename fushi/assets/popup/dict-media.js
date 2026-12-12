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

function rewriteDictLinks(html, dictName) {
    return html.replace(/<link[^>]*href=['"]([^'"]+)['"][^>]*>/gi, (match, href) => {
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

function hostedDictCss(css, dictName, theme) {
    return dictName === null
        ? rewriteDictScheme(css, theme)
        : constructDictCss(css, dictName, undefined, theme);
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
