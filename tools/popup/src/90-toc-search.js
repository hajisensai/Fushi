// =====================================================================
// 查词弹窗目录 + 内容内搜索（设计稿 fushi/build/popup_index_design，参照物书堂「目录下拉 +
// 内容を検索」）。词典正文的排版一个字不改，只在外面加导航：
//   · 每本词典的标题行（summary.dict-label）粘顶，右侧是「这本词典现在滚到哪」的位置条，
//     点它打开这一本的目录；
//   · 总目录（词条头 ☰ / 宿主顶栏按钮 / 键 T）列出全部词条 × 词典，展开看子目录；
//   · 内容内搜索（Ctrl+F / 目录里的入口）：n / m 计数、上一处 / 下一处、「全部 / 只看命中」、
//     三档范围（整个弹窗 / 某词条 / 某词条某词典）；
//
// 目录从哪来（按顺序，前者没结果才用后者，菜单里标出来源）：
//   ① 结构化词条（Yomitan）的 definitionTags 词性；
//   ② 词典正文自带的锚点：内部链接（#id / entry://#id）指向的 id / name；
//   ③ 排版推测：成串「编号 + 加粗 / 彩色短标签」、独立成行的小标题、方括号 / 全大写标签。
// 推不出来就只有词典名这一级，绝不硬造；判据里没有任何按词典名分支的代码。
//
// 「和原句有关」（黄点）只用确定性规则：变形链的英文原文说明（sourceDescription，宿主随
// deinflectionTrace 下发）给出原形的词性，与目录节点的词性比对；原句与正文加粗短语做子串
// 比对（词头那一段同时认 matched 的屈折形）。不涉及 AI、分词器、词形表。
//
// 性能：目录在首屏渲染完成（_firePopupRendered 非 stillRendering）之后空闲时一本一本地建，
// 滚动只在 rAF 里读几何；长释义切块（content-visibility）不影响结构扫描（样式照算、不排版）。
// =====================================================================

const FUSHI_TOC_LABEL_MAX = 42;
const FUSHI_TOC_MAX_NODES = 400;
const FUSHI_TOC_MAX_BLOCK_SCAN = 6000;
const FUSHI_TOC_SKIP_TAGS = new Set(['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT', 'RT', 'RP', 'IFRAME', 'SVG', 'svg', 'IMG', 'AUDIO', 'VIDEO', 'CANVAS', 'BUTTON', 'INPUT', 'SELECT', 'TEXTAREA']);
const FUSHI_TOC_SKIP_CLASSES = ['ruby-rt', 'ruby-reserve', 'dict-script-sandbox', 'fushi-find-fold'];
// 没有计算样式可读时（node 单测的假 DOM）按标签判块级。
const FUSHI_TOC_BLOCK_TAGS = new Set(['DIV', 'P', 'LI', 'UL', 'OL', 'DL', 'DT', 'DD', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6',
    'SECTION', 'ARTICLE', 'BLOCKQUOTE', 'TABLE', 'TBODY', 'THEAD', 'TR', 'HEADER', 'FOOTER', 'ASIDE', 'NAV', 'DETAILS', 'SUMMARY', 'HR', 'PRE', 'FIGURE']);
const FUSHI_TOC_HEADING_TAGS = new Set(['H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'DT']);

// 词性词表（数据，不是代码分支）：词典标签 / 小标题 / 变形说明里出现这些字样就归到对应词性。
// adv / adj 排在 verb 前：「形動」「adverb」里也含「動」「verb」。
const FUSHI_TOC_POS_RULES = [
    { pos: 'adv', re: /\badv(?:erbs?|\.)?(?![A-Za-z])|副詞|副词/i },
    { pos: 'adj', re: /\badj(?:ectives?|\.)?(?![A-Za-z])|形容[詞词动動]|形動/i },
    { pos: 'verb', re: /\bverbs?\b|\bvb\b|^v$|\bv[it]\.?(?![A-Za-z])|\bv\.(?=\s|$)|\bv-[a-z]+|動詞|动词|[［\[〔【(（]動|^動/i },
    { pos: 'noun', re: /\bnouns?\b|\bn\.(?=\s|$)|\bn-[a-z]+|名詞|名词|[［\[〔【(（]名|^名/i },
];
// 英文原文变形说明（Yomitan transforms 的 description）里「… of a verb」这类写法给出原形词性。
const FUSHI_TOC_TRACE_POS = { noun: 'noun', verb: 'verb', adjective: 'adj', adverb: 'adv' };

// 短语里的占位成分：sb / sth / ～ / 括号里的可选部分等，比对原句时当作「任意内容」。
const FUSHI_TOC_PHRASE_GAP = /\b(?:sb|sth|sb's|sth's|someone|someone's|something|somebody|somebody's|one's|oneself|somewhere)\b|[～〜~…—–―/]|\([^)]*\)|（[^）]*）|\[[^\]]*\]/gi;

function __fushiTocText(name, fallback, params) {
    let s = typeof window !== 'undefined' ? window['i18nToc' + name] : null;
    if (typeof s !== 'string' || !s) s = fallback;
    if (params) {
        for (const key of Object.keys(params)) s = s.split('{' + key + '}').join(String(params[key]));
    }
    return s;
}

// 目录 / 搜索键的显示：宿主按注册表注入（window.__fushiPopupTocKeys，改键 / 清空后跟着变，
// 清空 = 空串）；没注入（浏览器扩展）用本文件键盘监听的内置默认 T / Ctrl F（Mac ⌘F）。
function __fushiTocKeyHint(action) {
    const injected = window.__fushiPopupTocKeys;
    if (injected && typeof injected[action] === 'string') return injected[action];
    if (action === 'toc') return 'T';
    const mac = typeof navigator !== 'undefined' &&
        /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent || '');
    return mac ? '⌘F' : 'Ctrl F';
}

// 「目录（{key}）」：没有键时连同括号一起去掉，不写一个按了没反应的键。
function __fushiTocTipWithKey(template, key) {
    const text = String(template || '');
    if (key) return text.split('{key}').join(key);
    return text.replace(/\s*[(（]\{key\}[)）]/g, '').split('{key}').join('').trim();
}

function __fushiTocPosOf(text) {
    const s = String(text || '');
    if (!s) return '';
    for (const rule of FUSHI_TOC_POS_RULES) {
        if (rule.re.test(s)) return rule.pos;
    }
    return '';
}

// Yomitan 词性标签（JMdict 的 v1 / v5k / vs / adj-i / n …，以及英文词典直接写的 verb / noun）。
// 不是词性的标签返回 ''；是词性但不属于四大类的返回 'other'（照样参与分组）。
function __fushiTocPosOfTag(tag) {
    const t = String(tag || '').trim();
    if (!t) return '';
    const lower = t.toLowerCase();
    if (lower === 'vulg' || lower === 'vet') return '';
    if (isPartOfSpeech(lower) || /^(?:v\d|v[sktzir](?:-|$)|vs-|adj-|adv(?:-|$)|n(?:-|$)|pn$|prt$|conj$|int$|aux(?:-|$)|exp$|ctr$|pref$|suf$)/.test(lower)) {
        if (lower.startsWith('adv')) return 'adv';
        if (lower.startsWith('adj')) return 'adj';
        if (lower.startsWith('v')) return 'verb';
        if (lower === 'n' || lower.startsWith('n-')) return 'noun';
        return 'other';
    }
    // 不属于四大类、但确实是词性的（介词、连词、代词……）：照样用它的名字当组名。
    if (/^(?:prep(?:osition)?|conj(?:unction)?|pron(?:oun)?|det(?:erminer)?|art(?:icle)?|int(?:erj(?:ection)?)?|excl(?:amation)?|num(?:ber|eral)?|part(?:icle)?|abbr(?:eviation)?|pref(?:ix)?|suf(?:f(?:ix)?)?|phr(?:ase)?|contraction|介詞|介词|前置詞|接続詞|连词|代名詞|代词|感動詞|助詞|助動詞|連体詞)\.?$/i.test(t)) return 'other';
    return __fushiTocPosOf(t);
}

// 本次查词原形的词性（只在真的经过变形时才有，没变形的 place 既可能是名词也可能是动词）。
function __fushiTocLookupPos(entry) {
    const trace = entry && Array.isArray(entry.deinflectionTrace) ? entry.deinflectionTrace : [];
    for (const step of trace) {
        if (!step) continue;
        const src = String(step.sourceDescription || step.description || '');
        const m = /\bof an? (noun|verb|adjective|adverb)s?\b/i.exec(src);
        if (m) return FUSHI_TOC_TRACE_POS[m[1].toLowerCase()] || '';
    }
    return '';
}

function __fushiTocNorm(text) {
    return String(text || '').replace(/[​­]/g, '').replace(/\s+/g, ' ').trim();
}

function __fushiTocClip(text, max) {
    const s = __fushiTocNorm(text);
    const limit = max || FUSHI_TOC_LABEL_MAX;
    return s.length > limit ? s.slice(0, limit - 1).trimEnd() + '…' : s;
}

function __fushiTocHasClass(node, names) {
    const cl = node && node.classList;
    if (!cl || typeof cl.contains !== 'function') return false;
    for (const n of names) if (cl.contains(n)) return true;
    return false;
}

function __fushiTocSkipped(node) {
    return !!node && node.nodeType === 1 &&
        (FUSHI_TOC_SKIP_TAGS.has(node.tagName) || __fushiTocHasClass(node, FUSHI_TOC_SKIP_CLASSES));
}

function __fushiTocContains(outer, inner) {
    for (let n = inner; n; n = n.parentNode) if (n === outer) return true;
    return false;
}

// 计算样式（每次构建一张表，块级 / 加粗 / 颜色都从这里读）。没有 getComputedStyle 时按标签猜。
function __fushiTocStyleReader() {
    const cache = new Map();
    const read = (node) => {
        let st = cache.get(node);
        if (st) return st;
        let cs = null;
        try { cs = typeof getComputedStyle === 'function' ? getComputedStyle(node) : null; } catch (_) { cs = null; }
        const tag = node.tagName;
        const display = cs && cs.display ? String(cs.display) : (FUSHI_TOC_BLOCK_TAGS.has(tag) ? 'block' : 'inline');
        const weightRaw = cs && cs.fontWeight ? String(cs.fontWeight) : '';
        const weight = weightRaw === 'bold' || weightRaw === 'bolder' ? 700
            : (parseInt(weightRaw, 10) || ((tag === 'B' || tag === 'STRONG' || /^H[1-6]$/.test(tag)) ? 700 : 400));
        st = {
            block: !/^(?:inline|inline-block|inline-flex|inline-grid|inline-table|contents|ruby|ruby-text|ruby-base|none)$/.test(display),
            hidden: display === 'none',
            bold: weight >= 600,
            size: cs ? parseFloat(cs.fontSize) || 0 : 0,
            color: cs && cs.color ? String(cs.color) : '',
        };
        cache.set(node, st);
        return st;
    };
    return read;
}

// 结构扫描：按文档顺序走一遍词典正文，每个块级元素记一条「行首」——从块开头到第一个块级
// 子元素之前的行内内容（文字 + 行内元素及其加粗 / 着色）。排版推测与短语比对都吃这份记录。
// 返回可分步推进的扫描器：step(timeLeft) 至少走一块，timeLeft() 为假就停在块边界上，
// 全部走完返回 true。大词典一本就要上百毫秒，只能在本与本之间让出的话照样卡帧。
function __fushiTocScanner(body) {
    const style = __fushiTocStyleReader();
    const records = [];
    const order = new Map();
    let counter = 0;
    let scanned = 0;
    const blockColor = (node) => style(node).color;
    // 待走的块（栈，出栈顺序 = 文档顺序）。
    const todo = [body];
    // 全靠 <br> 换行的词典（整条释义是一个元素）：一行一条记录，跳转目标是行首那个 <br>。
    const splitLines = (rec, breaks) => {
        const lines = [];
        [{ at: 0, el: rec.el }, ...breaks].forEach((b, i) => {
            const end = i < breaks.length ? breaks[i].at : rec.text.length;
            const text = rec.text.slice(b.at, end);
            const norm = __fushiTocNorm(text);
            if (!norm) return;
            const inlines = rec.inlines.filter((x) => x.start >= b.at && x.start + x.text.length <= end)
                .map((x) => Object.assign({}, x, { start: x.start - b.at }));
            lines.push({ el: b.el, text, norm, inlines, bold: rec.bold, index: i ? order.get(b.el) : rec.index });
        });
        return lines;
    };
    const walk = (block) => {
        if (block.run) { // 排在开头那个子块后面的行内文字（见下），轮到它的文档位置了
            block.index = counter++;
            for (const inl of block.inlines) order.set(inl.el, block.index);
            records.push(block);
            return;
        }
        if (scanned++ > FUSHI_TOC_MAX_BLOCK_SCAN) return;
        order.set(block, counter++);
        const rec = { el: block, text: '', inlines: [], index: order.get(block), bold: style(block).bold, size: style(block).size };
        const baseColor = blockColor(block);
        let headOpen = true;
        const childBlocks = [];
        const breaks = [];
        // 夹在子块之间的行内文字各记一条。lead = 行首就是子块（编号自成一块）、它是后面第一段
        // 文字：「[1] move 移动」的小标题；其余的可能是短语名（释义块之间的加粗「take a bow」）。
        let run = null;
        let sawText = false;
        const takeRun = (el, st) => {
            const start = run.text.length;
            for (const c of el.childNodes || []) {
                if (c.nodeType === 3) run.text += c.nodeValue != null ? c.nodeValue : (c.textContent || '');
                else if (c.nodeType === 1 && !__fushiTocSkipped(c) && !style(c).hidden) takeRun(c, style(c));
            }
            const text = run.text.slice(start);
            if (text.trim()) run.inlines.push({ el, text, start, bold: st.bold, colored: !!st.color && !!baseColor && st.color !== baseColor, tag: el.tagName });
        };
        const takeInline = (node, depth) => {
            for (const child of node.childNodes || []) {
                if (child.nodeType === 3) {
                    const target = headOpen ? rec : run;
                    if (target) target.text += child.nodeValue != null ? child.nodeValue : (child.textContent || '');
                    continue;
                }
                if (child.nodeType !== 1 || __fushiTocSkipped(child)) continue;
                const st = style(child);
                if (st.hidden) continue;
                // 折叠块（「2 examples」）即使排成行内，也不是这一行的文字。
                if (st.block || child.tagName === 'DETAILS') {
                    headOpen = false;
                    childBlocks.push(child);
                    // 块可能藏在一层行内元素里（大辞泉：编号块与释义同在一个 span）：后面的文字一样要记。
                    sawText = sawText || !!rec.text.trim() || !!(run && run.text.trim());
                    run = { run: true, lead: !sawText, el: block, text: '', inlines: [], index: 0 };
                    childBlocks.push(run);
                    continue;
                }
                order.set(child, counter++);
                if (child.tagName === 'BR') {
                    const target = headOpen ? rec : run;
                    if (target) target.text += '\n';
                    if (headOpen) breaks.push({ at: rec.text.length, el: child });
                    continue;
                }
                if (headOpen && child.tagName === 'SUP' && /^\s*\d{1,2}\s*$/.test(child.textContent || '')) {
                    // 同形词编号（place<sup>2</sup>）：记成上标数字，目录里读作「place²」而不是「place2」。
                    rec.text += String(child.textContent).trim().replace(/\d/g, (d) => '⁰¹²³⁴⁵⁶⁷⁸⁹'[d]);
                    continue;
                }
                if (headOpen) {
                    const start = rec.text.length;
                    takeInline(child, depth + 1);
                    const text = rec.text.slice(start);
                    if (text.trim()) {
                        rec.inlines.push({
                            el: child,
                            text: text,
                            start: start,
                            bold: st.bold,
                            colored: !!st.color && !!baseColor && st.color !== baseColor,
                            tag: child.tagName,
                        });
                    }
                } else {
                    // 行首之后的行内元素里若藏着块（不规范但常见）：整个当一块继续扫，它自己的文字也不丢。
                    if (!Array.from(child.children || []).some((c) => !__fushiTocSkipped(c) && style(c).block)) takeRun(child, st);
                    else { childBlocks.push(child); run = { run: true, lead: false, el: block, text: '', inlines: [], index: 0 }; childBlocks.push(run); }
                }
            }
        };
        takeInline(block, 0);
        rec.norm = __fushiTocNorm(rec.text);
        // 顶层有序列表（不在别的列表项里）的第 N 项，至少三项才算成串的义项。
        if (block.tagName === 'LI' && block.parentElement && block.parentElement.tagName === 'OL') {
            const ol = block.parentElement;
            let nested = false;
            // 弹窗自己给多条释义套的 <ol><li> 在 .glossary-content 外面，不算「在别的列表项里」。
            for (let n = ol.parentElement; n && n !== body && !__fushiTocHasClass(n, ['glossary-content']); n = n.parentElement) if (n.tagName === 'LI') { nested = true; break; }
            const items = (ol.children || []).filter ? ol.children.filter((c) => c.tagName === 'LI') : Array.from(ol.children || []).filter((c) => c.tagName === 'LI');
            if (!nested && items.length >= 3) rec.implicitNo = items.indexOf(block) + 1;
        }
        if (!rec.norm && rec.implicitNo) {
            // 列表项的字都在子块里（结构化词条的「标签行 + 释义」）：释义到子块里取。
            rec.norm = String(rec.implicitNo);
        }
        if (breaks.length >= 3) records.push(...splitLines(rec, breaks));
        else if (rec.norm) records.push(rec);
        for (let i = childBlocks.length - 1; i >= 0; i--) {
            const child = childBlocks[i];
            if (child.run) { child.norm = __fushiTocNorm(child.text); if (!child.norm) continue; }
            todo.push(child);
        }
    };
    const step = (timeLeft) => {
        while (todo.length) {
            walk(todo.pop());
            if (timeLeft && !timeLeft()) break;
        }
        return !todo.length;
    };
    return { step, result: { records, order, style } };
}

// ---------- 来源 ①：结构化词条的词性 ----------
// 一条释义的标签：一个块（<li>）一段，用「; 」隔开；直接取 textContent 会粘成「to taketo pick up」。
function __fushiTocGlossLabel(content, scan) {
    const parts = [];
    let length = 0;
    for (const rec of scan ? scan.records : []) {
        if (length > 36) break;
        if (!__fushiTocContains(content, rec.el)) continue;
        // 折叠的词源 / 例句、整行都是链接的出处不是释义。
        let folded = false;
        for (let n = rec.el; n && n !== content; n = n.parentNode) if (n.tagName === 'DETAILS') folded = true;
        if (folded || rec.inlines.some((x) => x.tag === 'A' && x.start === 0)) continue;
        const text = __fushiTocNorm(__fushiTocMeaning(rec, 0));
        if (!text) continue;
        parts.push(text);
        length += text.length + 2;
    }
    return __fushiTocClip(parts.join('; ') || content.textContent, 36);
}

function __fushiTocFromTags(body, scan) {
    const items = body && body.__fushiTocItems;
    if (!Array.isArray(items) || items.length < 2) return null;
    const contents = body.querySelectorAll ? body.querySelectorAll('.glossary-content') : [];
    const byGloss = new Map();
    for (const c of contents) {
        const gi = c.dataset ? c.dataset.fushiGloss : c.getAttribute && c.getAttribute('data-fushi-gloss');
        if (gi != null && !byGloss.has(String(gi))) byGloss.set(String(gi), c);
    }
    const groups = [];
    let current = null;
    let senseNo = 0;
    let sawPos = false;
    for (const item of items) {
        const content = byGloss.get(String(item.glossaryIndex));
        if (!content) continue;
        const target = content.parentElement || content;
        if (target.hasAttribute && target.hasAttribute('data-fushi-empty-record')) continue;
        const tags = parseTags(item.definitionTags).filter((tag) => !NUMERIC_TAG.test(tag));
        const posTags = tags.filter((tag) => __fushiTocPosOfTag(tag));
        const key = posTags.join(' ');
        if (key) sawPos = true;
        if (!current || (key && key !== current.key)) {
            let pos = '';
            for (const tag of posTags) {
                const p = __fushiTocPosOfTag(tag);
                if (p && p !== 'other') { pos = p; break; }
            }
            current = { key, label: key, el: target, pos, children: [] };
            groups.push(current);
        }
        senseNo++;
        current.children.push({ label: senseNo + '. ' + __fushiTocGlossLabel(content, scan), el: target, pos: current.pos });
    }
    if (!sawPos) return null;
    // 一条记录 = 一个词性、义项都排在正文里（牛津）：只列「verb」「noun」没有用，把正文的义项挂上来。
    if (scan) {
        const { senses } = __fushiTocCollect(scan);
        for (const g of groups) {
            const inner = senses.filter((s) => __fushiTocContains(g.el, s.el));
            if (inner.length > g.children.length) g.children = inner.map((s) => ({ label: s.label, el: s.el, pos: g.pos }));
        }
    }
    const nodes = groups.map((g) => ({
        // 只有一条义项的词性：直接把释义写在这一行，不写「1 项」。
        label: g.children.length === 1 ? __fushiTocClip((g.label || '') + ' ' + g.children[0].label.replace(/^\d+\. /, '')) : (g.label || '—'),
        el: g.el,
        pos: g.pos,
        count: g.children.length > 1 ? g.children.length : 0,
        children: g.children.length > 1 ? g.children : [],
    }));
    const total = nodes.reduce((n, g) => n + 1 + g.children.length, 0);
    return total >= 2 ? nodes : null;
}

// ---------- 来源 ②：词典自带锚点 ----------
function __fushiTocFromAnchors(body, scan) {
    if (!body || typeof body.querySelectorAll !== 'function') return null;
    const anchorById = new Map();
    for (const node of body.querySelectorAll('[id], a[name]')) {
        if (__fushiTocSkipped(node)) continue;
        const id = node.getAttribute('id') || node.getAttribute('name');
        if (id && !anchorById.has(id)) anchorById.set(id, node);
    }
    if (!anchorById.size) return null;
    const linkLabel = new Map();
    for (const a of body.querySelectorAll('a[href]')) {
        const fragment = dictFragmentOf(String(a.getAttribute('href') || '').trim());
        if (fragment === null || !anchorById.has(fragment) || linkLabel.has(fragment)) continue;
        linkLabel.set(fragment, __fushiTocNorm(a.textContent));
    }
    const orderOf = (node) => {
        for (let n = node; n; n = n.parentNode) {
            if (scan.order.has(n)) return scan.order.get(n);
        }
        return Number.MAX_SAFE_INTEGER;
    };
    const headOf = (node) => {
        // 空锚点（<a name>）没有字：取它所在块的行首，再不行取后面的兄弟。
        const own = __fushiTocNorm(node.textContent);
        if (own) return own;
        const rec = scan.records.find((r) => r.el === node || __fushiTocContains(r.el, node));
        if (rec) return rec.norm;
        const next = node.nextElementSibling || node.nextSibling;
        return next ? __fushiTocNorm(next.textContent) : '';
    };
    const nodes = [];
    const seen = new Set();
    const push = (id, label) => {
        const target = anchorById.get(id);
        if (!target || seen.has(target)) return;
        seen.add(target);
        let text = label || '';
        if (text.length < 3) text = __fushiTocNorm((text ? text + ' ' : '') + headOf(target));
        if (!text) return;
        nodes.push({ label: __fushiTocClip(text), el: target, pos: __fushiTocPosOf(text), children: [] });
    };
    for (const [id, label] of linkLabel) push(id, label);
    if (nodes.length < 2) {
        // 没有内部链接时只认 <a name> 空锚点（id 太常见，很多词典给每个 span 都编号）。
        nodes.length = 0;
        seen.clear();
        for (const [id, node] of anchorById) {
            if (node.tagName === 'A' && node.getAttribute('name') && !__fushiTocNorm(node.textContent)) push(id, '');
        }
    }
    if (nodes.length < 2) return null;
    nodes.sort((a, b) => orderOf(a.el) - orderOf(b.el));
    return nodes.slice(0, FUSHI_TOC_MAX_NODES);
}

// ---------- 来源 ③：排版推测 ----------
const FUSHI_TOC_NUMBER = /^\s*(?:[(（]\s*(\d{1,3})\s*[)）]|(\d{1,3})(?=[.)）．、:：\s]|$)|([①-⑳㉑-㉟❶-❿➀-➉⑴-⒇㊀-㊉]))[.)）．、:：]?\s*/;
const FUSHI_TOC_BRACKET = /^\s*([[【［〔〈《]([^\]】］〕〉》]{1,14})[\]】］〕〉》])\s*/;
// 全大写语法标签（N-COUNT / V-T / PHRASE / ADJ-GRADED）：单字母段也要认（N-、V-），总字母数在用处再卡 ≥3。
const FUSHI_TOC_CAPS = /^\s*([A-Z]+(?:[-‐][A-Z]+)*(?: (?!CEFR)[A-Z]{4,})*)(?=[\s,;:.]|$)\s*/;

// 词性词整段匹配（词头行、「━ vt.」这类分组行、义项前的「[transitive]」）。
const FUSHI_TOC_POS_WORD = /^(?:(?:ambi|in)?transitive(?: verb)?|(?:(?:phrasal|modal|auxiliary|linking|plural|proper|count|noncount|uncountable|countable|combining|indefinite|definite) )*(?:noun|verb|adjective|adverb|preposition|conjunction|pronoun|determiner|interjection|exclamation|article|prefix|suffix|abbreviation|number|form)s?|n|v|vb|vt|vi|v\.?[it]|adj|adv|prep|conj|pron|int|interj|det|abbr|pref|suf|aux|(?:自|他|自他)?動(?:詞|[一-龠]{0,3})?|名詞?|代名?詞?|形容?動?詞?|副詞?|連体詞?|接続?詞?|感動?詞?|助動?詞?|前置?詞?|冠詞?|名\s*[・･]\s*自?他?スル)\.?$/i;
// 语法 / 语域标注整段匹配：「informal 非正式用语」「no passive」「chiefly US」不是释义。
const FUSHI_TOC_NOTE_WORD = /^(?:(?:chiefly|especially|mainly|usually|often|also|sometimes|very|not|no|never|only) )*(?:informal|formal|spoken|written|literary|old-fashioned|old use|dated|archaic|obsolete|rare|slang|humorous|disapproving|approving|technical|figurative|singular|plural|countable|uncountable|count|noncount|passive|progressive|before noun|US|British|American|Australian|Scottish|North American|(?:American|British|Australian) English)$/i;
const FUSHI_TOC_DECOR = /^[\s━─—–\-・･•■□◆◇●○▶►▸★☆|│:：;；,，、.．]+/;
// 释义前面的说明：方括号语法 / 语域标注、CEFR 等级、及物性。
const FUSHI_TOC_LEAD_NOTE = /^(?:\[[^\]]{1,60}\]|［[^］]{1,40}］|〔[^〕]{1,40}〕|[(（](?:in)?transitive[^)）]{0,20}[)）]|(?:CEFR[-‐ ]?)[ABC][12]?(?![A-Za-z0-9])|[ABC][12](?=\s|$)|(?:不?及物|不?可数|[单單][数數]|[复複][数數]|[常通]?[常用]于[^\s,，;；\[]{1,10})(?=[\s,，;；\[]|$)|(?:often |usually |also |not |only |never )+(?:passive|singular|plural|progressive|before noun|transitive|intransitive)(?![A-Za-z]))/i;
const FUSHI_TOC_PICTOGRAPH = /^[\p{Extended_Pictographic}\uFE0F\u200D]+/u;
const FUSHI_TOC_SUBNUMBER = /^(?:[(（]\s*(?:\d{1,2}|[a-z])\s*[)）]|\d{1,2}\s*[)）]|[a-z][.)）](?=\s|$))/;

function __fushiTocIsPosWord(text) {
    const t = __fushiTocNorm(text).replace(FUSHI_TOC_DECOR, '').replace(/^[［\[〔【(（]\s*|\s*[］\]〕】)）]$/g, '').trim();
    return !!t && FUSHI_TOC_POS_WORD.test(t);
}

// 释义前的标注（词性 / 语法 / 语域），双语词典在英文后面跟着译名：「transitive 及物」。
function __fushiTocIsNote(text) {
    const t = __fushiTocNorm(text).replace(FUSHI_TOC_DECOR, '').replace(/^\[\s*|\s*\]$/g, '').trim();
    const latin = /^[A-Za-z]/.test(t) ? t.replace(/[\s]*[一-鿿][一-鿿，、；（）\s]*$/, '') : t;
    return !!latin && (FUSHI_TOC_NOTE_WORD.test(latin) || FUSHI_TOC_POS_WORD.test(latin));
}

// 行首的小标签（领域 / 语域色块）与后面的释义之间没有空格，靠样式隔开：「FINANCE|the amount」。
function __fushiTocIsChip(rec, inl) {
    const t = inl.text.trim();
    const next = rec.text[inl.start + inl.text.length] || '';
    // 全大写主题标签（牛津「OPINION AND ARGUMENT (C2)」）。
    if (/^[A-Z][A-Z ,]{3,40}(?:\([ABC][12]\))?$/.test(t)) return rec.text.length > inl.start + inl.text.length;
    return t.length >= 2 && t.length <= 20 && /[A-Za-z]$/.test(inl.text) && /[A-Za-z]/.test(next) &&
        (/^[A-Z][A-Z ]+$/.test(t) || /[a-z]$/.test(t) && /[A-Z]/.test(next));
}

// 编号的写法：(1) 'p'、1 'd'、① 'c'、❶ 'b'。同一本词典里不同写法是不同层级。
function __fushiTocNumberKind(raw) {
    if (/[(（)）⑴-⒇]/.test(raw)) return 'p';
    if (/[❶-❿➀-➉]/.test(raw)) return 'b';
    if (/[㊀-㊉]/.test(raw)) return 'k';
    return /[①-⑳㉑-㉟]/.test(raw) ? 'c' : 'd';
}

const FUSHI_TOC_KANJI_DIGITS = '一二三四五六七八九十';

// 编号的数值：判断「又从 1 数起」要用，写法不限（1、①、❶、㊀）。
function __fushiTocNumberValue(num) {
    if (/^\d+$/.test(num)) return Number(num);
    const code = num.codePointAt(0);
    for (const [first, last, base] of [[0x2460, 0x2473, 1], [0x3251, 0x325F, 21], [0x2776, 0x277F, 1], [0x2780, 0x2789, 1], [0x2474, 0x2487, 1], [0x3280, 0x3289, 1]]) {
        if (code >= first && code <= last) return code - first + base;
    }
    return NaN;
}

// 「一 自分のものとして持つ。」「二 …」：汉字数字排成一串的是义项上面那一层分组。
function __fushiTocKanjiGroups(records) {
    const groups = [];
    let run = [];
    const flush = () => { if (run.length >= 2) groups.push(...run); run = []; };
    for (const rec of records) {
        const m = rec.run ? null : /^[■［\[(（]?([一二三四五六七八九十])[■］\])）]?(?=[\s(（〔［【〘①-⑳㊀-㊉]|$)/.exec(rec.norm);
        if (!m) continue;
        const value = FUSHI_TOC_KANJI_DIGITS.indexOf(m[1]) + 1;
        if (value === 1) flush(); else if (value !== run.length + 1) continue;
        run.push({ label: __fushiTocClip(rec.norm), el: rec.el, index: rec.index });
    }
    flush();
    return groups;
}

// 编号又从 1 数起 = 上面还有一层（另一个词头、另一个词性），那一行却不一定加粗。
// 取装着这一串、又不含上一串的最外层元素，它开头的那一行就是组名。
function __fushiTocRestartHeadings(records, senses, headings, inDetails) {
    const starts = senses.filter((s, i) => !i || __fushiTocNumberValue(s.num) === 1);
    if (starts.length < 2) return [];
    const usable = (rec) => rec && !rec.run && !/^\d+\s*[）)．.、]/.test(rec.norm) && rec.norm.length <= 60 && /\p{L}/u.test(rec.norm) && !/^[「『・•＊*]|[。.]$/.test(rec.norm) && !inDetails(rec.el);
    const out = [];
    starts.forEach((s, i) => {
        const before = senses[senses.indexOf(s) - 1];
        const from = before ? before.index : -1;
        const other = before || starts[i + 1];
        let scope = null;
        for (let n = s.el; n && !__fushiTocContains(n, other.el); n = n.parentNode) scope = n;
        // 这一串自己的范围里已有小标题就用它；范围外的（上一个词头末尾的「地名」「子見出し」）不算。
        if (headings.some((h) => h.index > from && h.index <= s.index && (!scope || (h.posLine && !__fushiTocIsPosWord(h.label)) || (!h.posLine && __fushiTocContains(scope, h.el))))) return;
        let title = null;
        // 只写词性的行（「〔名〕」）在的话，词头必在它前面。
        const pos = headings.find((h) => h.index > from && h.index <= s.index && h.posLine);
        for (let k = before ? before.at + 1 : 0; scope && k < s.at && !title && (!pos || records[k].index < pos.index); k++) {
            if (__fushiTocContains(scope, records[k].el) && usable(records[k])) title = records[k];
        }
        if (!title && !pos && s.at > (before ? before.at + 1 : 0) && usable(records[s.at - 1])) title = records[s.at - 1];
        if (title && !headings.some((h) => h.index === title.index)) out.push({ label: __fushiTocClip(title.norm), el: title.el, index: title.index });
    });
    // 只找到个别几组的名字：后面没名字的几串会全堆进前一组，不如不分。
    return out.length >= 2 || headings.length ? out : [];
}

// 行内 [from] 之后真正的释义文字：剥掉语法 / 等级标注、子编号（a、(1)）、词性词与冒号。
function __fushiTocMeaning(rec, from) {
    let at = from;
    let afterNote = false;
    for (let guard = 0; guard < 20; guard++) {
        const rest = rec.text.slice(at);
        const m = /^\s+/.exec(rest) || FUSHI_TOC_DECOR.exec(rest) || FUSHI_TOC_LEAD_NOTE.exec(rest) || FUSHI_TOC_SUBNUMBER.exec(rest) || FUSHI_TOC_PICTOGRAPH.exec(rest);
        if (m) { at += m[0].length; continue; }
        // 单字母子编号与词性词只在自成一个行内元素时才剥：「a person who」的 a 是冠词。
        const inl = rec.inlines.find((x) => x.start <= at && x.start + x.text.length > at && rec.text.slice(x.start, at).trim() === '' &&
            ((/^\s*[a-z]\s*$/.test(x.text) && (x.bold || x.colored)) || __fushiTocIsNote(x.text) || __fushiTocIsChip(rec, x)));
        if (!inl) {
            // 双语词典里英文标注后面单独成段的译名：「transitive|及物」。
            const zh = afterNote && rec.inlines.find((x) => x.start === at && x.text.length <= 12 && /^[一-鿿，、；（）\s]+$/.test(x.text));
            if (!zh) break;
            at = zh.start + zh.text.length;
            continue;
        }
        afterNote = true;
        at = inl.start + inl.text.length;
    }
    return rec.text.slice(at);
}

// 义项标签：行首的加粗或着色短语（LDOCE 的 signpost「1 position …」），没有就取释义开头。
// 正文句子中间加粗的词头（「A place is …」）不是标签。
function __fushiTocLabelOf(rec, from, category) {
    // 释义后面跟着的全大写主题标签（牛津「… 奔跑 HEALTH AND FITNESS (A1)」）不进标签。
    const meaning = __fushiTocNorm(__fushiTocMeaning(rec, from)).replace(/(\S)\s+[A-Z][A-Z ]{4,}(?:\([ABC][12]\))?$/, '$1');
    let label = '';
    for (const inl of rec.inlines) {
        if (inl.start + inl.text.length <= from || !(inl.bold || inl.colored)) continue;
        const t = __fushiTocNorm(inl.text);
        if (t.length < 2 || t === category || t.length > FUSHI_TOC_LABEL_MAX || !meaning.startsWith(t) || __fushiTocIsNote(t)) continue;
        if (/^[A-Z][A-Z-]+$/.test(t) && t.length <= 14) continue;
        // 同一处开头的嵌套元素取最外层：「carry/lead 携带；带领」不只取前半。
        if (t.length > label.length) label = t;
    }
    return { label: label || __fushiTocClip(meaning, 36), meaning: __fushiTocClip(meaning, 36) };
}

function __fushiTocSenseOf(rec) {
    const text = rec.text;
    let m = FUSHI_TOC_NUMBER.exec(text);
    let numText = '';
    if (m) {
        numText = (m[1] || m[2] || m[3] || '').trim();
    } else {
        // 编号单独放在行首第一个行内元素里、紧贴后文（<span class=num>1</span>area）。
        const first = rec.inlines[0];
        const lead = first && text.slice(0, first.start).trim() === '' ? first.text.trim() : '';
        if (/^(?:\d{1,3}|[①-⑳㉑-㉟❶-❿➀-➉㊀-㊉])$/.test(lead)) {
            numText = lead;
            m = { 0: text.slice(0, first.start + first.text.length) };
            const close = /^\s*[)）]/.exec(text.slice(m[0].length));
            if (close) m = { 0: m[0] + close[0] };
        }
    }
    const kind = __fushiTocNumberKind(m && numText ? m[0] : '');
    if (!numText && rec.el.tagName === 'LI' && rec.implicitNo) {
        // 有序列表的项（编号由 CSS 画、不在文字里）：按项序编号。
        numText = String(rec.implicitNo);
        m = { 0: '' };
    }
    if (!numText) return null;
    // 「8 画」「3 年」「2 級」是数量，不是编号。
    if (/^\s*(?:画|年|月|日|級|级|世紀|世纪|回|個|个)(?![぀-ゟ])/.test(text.slice(m[0].length))) return null;
    const restStart = m[0].length;
    const rest = text.slice(restStart);
    let category = '';
    let tailStart = restStart;
    const caps = FUSHI_TOC_CAPS.exec(rest);
    const bracket = FUSHI_TOC_BRACKET.exec(rest);
    if (bracket && __fushiTocBracketIsTitle(bracket)) { category = bracket[1]; tailStart = restStart + bracket[0].length; }
    else if (caps && caps[1].replace(/[-‐ ]/g, '').length >= 3 && caps[1] !== 'CEFR') { category = caps[1]; tailStart = restStart + caps[0].length; }
    const { label, meaning } = __fushiTocLabelOf(rec, tailStart, category);
    return {
        num: numText, kind, labelled: !!label, category, el: rec.el, name: label, meaning,
        label: __fushiTocClip(numText + ' ' + label),
        // 大类行（「② OTHER USES 其他用法」）整行都是名字，不拆分类标签。
        title: __fushiTocClip(numText + ' ' + rest),
    };
}

// 方括号小标题（【文法】［名］）。ASCII 方括号里的拉丁文是语法说明（[+ object]），不是标题。
function __fushiTocBracketIsTitle(match) {
    return !(/^\s*\[/.test(match[0]) && !/[぀-ヿ一-鿿가-힯]/.test(match[2]));
}

// 词头行 / 词性分组行：「take /teɪk/ verb」「transitive verb」「━ vt.」「━━ 動 （takes …）」。
function __fushiTocPosLineOf(rec) {
    for (const inl of rec.inlines) {
        if (inl.start > 60) break;
        if (!__fushiTocIsPosWord(inl.text)) continue;
        const before = rec.text.slice(0, inl.start);
        const rawHead = __fushiTocNorm(before.replace(/\/[^/]{1,40}\/|\\[^\\]{1,40}\\|[●○♦◆★☆]+|\b[SW][123]\b/g, ' ')).replace(FUSHI_TOC_DECOR, '')
            .replace(/[\s━─—–［\[〔【(（]+$/, '');
        if (rawHead) {
            // 前面只能是加粗 / 着色的词头，不能是普通正文。
            if (rawHead.length > 30 || !rec.inlines.some((x) => (x.bold || x.colored) && x.start < inl.start && __fushiTocNorm(x.text).startsWith(rawHead))) return null;
            if (/^\d{1,3}\W*$/.test(rawHead) || /^[①-⑳❶-❿]/.test(rawHead)) return null;
        }
        // 同形词编号贴在词头前后（¹take、take1）：写成上标放到后面，与「place²」同一种读法。
        const head = rawHead.replace(/^(\d{1,2})\s*(?=[^\d\s])(.*)$/, '$2$1').replace(/([^\d\s])(\d{1,2})$/, (_, w, n) => w + n.replace(/\d/g, (d) => '⁰¹²³⁴⁵⁶⁷⁸⁹'[d]));
        const pos = __fushiTocNorm(inl.text).replace(FUSHI_TOC_DECOR, '');
        return { label: __fushiTocClip(head ? head + ' ' + pos : pos), el: rec.el, pos: __fushiTocPosOf(pos) || __fushiTocPosOf('［' + pos),
            tail: __fushiTocClip(__fushiTocMeaning(rec, inl.start + inl.text.length), 36), posLine: true };
    }
    return null;
}

function __fushiTocHeadingOf(rec) {
    const text = rec.norm;
    if (!text || text.length > FUSHI_TOC_LABEL_MAX + 18) return null;
    // 双语对照的语言标（中 / EN）和没有字的装饰（➮、【】）、参见箭头行都不是小标题。
    if (/^(?:中|日|英|EN|JP|CN|ZH|JA)$/.test(text) || /^[→⇒➡]/.test(text) || !/\p{L}/u.test(text)) return null;
    if (/[.。!?！？]$/.test(text) && !/\.\.\.$/.test(text)) return null;
    const tag = rec.el.tagName;
    if (FUSHI_TOC_HEADING_TAGS.has(tag)) return { label: __fushiTocClip(text), el: rec.el };
    const bracket = FUSHI_TOC_BRACKET.exec(text);
    if (bracket && !__fushiTocBracketIsTitle(bracket)) return null;
    if (bracket && bracket[0].trim().length >= text.length - 2) return { label: __fushiTocClip(text), el: rec.el, bracket: true };
    // 加粗为主的短行：行首第一个行内元素就是加粗的，且加粗部分占非空字符的一半以上。
    const first = rec.inlines[0];
    // 字号比前后正文都大的短行（不加粗、只放大的小标题）。
    if (rec.large && !rec.run) return { label: __fushiTocClip(text), el: rec.el };
    if (rec.bold && !rec.run && tag !== 'TH' && tag !== 'TD') return { label: __fushiTocClip(text), el: rec.el };
    if (!first || !first.bold || rec.text.slice(0, first.start).trim()) return null;
    let boldChars = 0;
    for (const inl of rec.inlines) if (inl.bold) boldChars += inl.text.replace(/\s+/g, '').length;
    const all = text.replace(/\s+/g, '').length;
    if (all === 0 || boldChars / all < 0.5) return null;
    return { label: __fushiTocClip(text), el: rec.el };
}

// 义项的范围：与相邻义项的最近公共祖先下、装着它的那个子元素（编号常常单独成块，释义在旁边）。
function __fushiTocSenseContainers(senses) {
    const childUnderCommon = (a, b) => {
        const up = new Set();
        for (let n = b; n; n = n.parentNode) up.add(n);
        let child = a;
        while (child.parentNode && !up.has(child.parentNode)) child = child.parentNode;
        return up.has(child) ? null : child;
    };
    const depth = (n) => { let d = 0; for (; n; n = n.parentNode) d++; return d; };
    return new Set(senses.map((s, i) => {
        let best = s.el;
        let bestDepth = -1;
        for (const other of [senses[i - 1], senses[i + 1]]) {
            const c = other && childUnderCommon(s.el, other.el);
            const d = c ? depth(c) : -1;
            if (d > bestDepth) { best = c; bestDepth = d; }
        }
        return best;
    }));
}

// 释义块之间整段加粗的短文字：短语 / 派生词的名字。
function __fushiTocPhraseHeadingOf(rec) {
    const text = rec.norm;
    if (text.length < 3 || text.length > FUSHI_TOC_LABEL_MAX || /[.。!?！？:：]$/.test(text)) return null;
    const bold = rec.inlines.filter((x) => x.bold);
    const chars = (t) => t.replace(/\s+/g, '').length;
    if (!bold.length || bold.reduce((n, x) => n + chars(x.text), 0) < chars(rec.text) * 0.9) return null;
    return { label: text, el: bold[0].el };
}

function __fushiTocCollect(scan) {
    let senses = [];
    let headings = [];
    const records = scan.records;
    const inDetails = (el) => {
        for (let n = el; n && !__fushiTocHasClass(n, ['glossary-content']); n = n.parentNode) {
            if (n.tagName === 'DETAILS') return true;
        }
        return false;
    };
    const found = records.map((rec) => {
        if (rec.run) return {}; // 只当前面那个编号的标签，或自己就是短语名
        const line = __fushiTocPosLineOf(rec);
        return line ? { line } : { sense: __fushiTocSenseOf(rec) };
    });
    // 正文字号取字数最多的那一档；整行都大一号的才算放大的标题。
    const sizes = new Map();
    for (const rec of records) if (rec.size && !inDetails(rec.el)) sizes.set(rec.size, (sizes.get(rec.size) || 0) + rec.norm.length);
    const bodySize = [...sizes].sort((a, b) => b[1] - a[1])[0];
    if (bodySize) for (const rec of records) rec.large = rec.size >= bodySize[0] * 1.04 && rec.norm.length <= 40;
    let senseEl = null;
    records.forEach((rec, i) => {
        if (rec.run) {
            const phrase = rec.lead ? null : __fushiTocPhraseHeadingOf(rec);
            if (phrase) headings.push(Object.assign(phrase, { index: rec.index, folded: inDetails(rec.el) }));
            return;
        }
        const { line, sense } = found[i];
        if (sense) {
            // 编号自成一块：释义在后面的块里，取到下一个编号为止的第一处文字。
            for (let k = i + 1; !sense.labelled && k < records.length && k <= i + 6 && !found[k].sense; k++) {
                if (found[k].line && !__fushiTocContains(rec.el, records[k].el)) break;
                if (records[k].run && !records[k].lead) continue;
                const { label, meaning } = __fushiTocLabelOf(records[k], 0, '');
                if (!label) continue;
                Object.assign(sense, { labelled: true, name: label, meaning, label: __fushiTocClip(sense.num + ' ' + label) });
            }
            senses.push(Object.assign(sense, { at: i, index: rec.index, folded: inDetails(rec.el) }));
            senseEl = rec.el;
            return;
        }
        if (!line && senseEl && __fushiTocContains(senseEl, rec.el)) return;
        const heading = line || __fushiTocHeadingOf(rec);
        if (heading) headings.push(Object.assign(heading, { index: rec.index, folded: inDetails(rec.el) }));
    });
    // 折叠面板（词族、例句）里的编号与小标题不是词条结构；整条都在折叠里的词典除外。
    if (senses.filter((s) => !s.folded).length >= 2) {
        senses = senses.filter((s) => !s.folded);
        headings = headings.filter((h) => !h.folded);
    }
    // 只有编号、后面也找不到释义的（交叉引用、重复画的编号）：点了也不知道是什么，不列。
    senses = senses.filter((s) => s.labelled);
    // 同一个编号紧挨着出现两次（标题行一次、释义行一次）是同一条义项。
    // 其中一条是整行加粗的标题（文型词典：先列一行「1. いい a. … b. …」的索引，再是标题「1. いい」）就留标题。
    senses = senses.filter((s, i) => {
        const same = (o) => o && o.kind === s.kind && o.num === s.num;
        const bold = (o) => records[o.at].bold === true;
        if (same(senses[i + 1]) && bold(senses[i + 1]) && !bold(s)) return false;
        // 词条开头的索引（「1. いい」「2. …がいい」）在正文里还有同名的标题：只留标题。
        if (!bold(s) && senses.some((o, k) => k > i && same(o) && o.name === s.name && bold(o))) return false;
        return !same(senses[i - 1]) || (bold(s) && !bold(senses[i - 1]));
    });
    // 几条义项的标签一模一样（「Good means …」「Good is …」开头加粗的都是词头）：改用释义。
    const names = new Map();
    for (const s of senses) names.set(s.name, (names.get(s.name) || 0) + 1);
    const meanings = new Map();
    for (const s of senses) meanings.set(s.meaning, (meanings.get(s.meaning) || 0) + 1);
    for (const s of senses) {
        if (names.get(s.name) < 2) continue;
        let text = s.meaning;
        if (meanings.get(s.meaning) > 1) {
            // 连释义开头都一样（每条都写「comparative of good」）：再往后取一处不同的文字。
            for (let k = s.at + 1; k < records.length && k <= s.at + 6 && !found[k].sense; k++) {
                const { meaning } = __fushiTocLabelOf(records[k], 0, '');
                if (meaning && !meanings.has(meaning)) { text = meaning; break; }
            }
        }
        s.label = __fushiTocClip(s.num + ' ' + text);
    }
    // 编号写法不同 = 层级不同：第一种是主义项，后出现的是它的子项。① 下面挂 1、2、3 的是「大类 + 义项」。
    let sections = [];
    const kinds = [...new Set(senses.map((s) => s.kind))];
    if (kinds.length > 1) {
        const top = senses.filter((s) => s.kind === kinds[0]);
        const sub = senses.filter((s) => s.kind === kinds[1]);
        // 子编号在每一大类里从头数起；只数了一遍的（释义前的「1）…2）…」摘要）不是大类。
        const restarts = sub.filter((s) => s.num === '1').length >= 2;
        if ((kinds[0] === 'c' || kinds[0] === 'b') && kinds[1] === 'd' && top.length >= 2 && restarts) {
            sections = top;
            senses = sub;
        } else if (kinds[0] === 'p' && sub.length >= 2) {
            senses = sub;
        } else if (top.length >= 2) {
            senses = top;
        }
    }
    if (senses.length >= 2) {
        // 义项里面的加粗短行（搭配、子义项字母）属于那条义项，不是词典的小标题。
        const containers = __fushiTocSenseContainers(senses);
        const inside = (el) => { for (let n = el; n; n = n.parentNode) if (containers.has(n)) return true; return false; };
        headings = headings.filter((h) => h.posLine ? !senses.some((s) => __fushiTocContains(s.el, h.el)) : !inside(h.el));
    }
    if (sections.length) {
        // 大类之后仍有自己的小标题（短语动词逐条列在后面）：照样分组，不全堆进最后一个大类。
        const first = sections[0].index;
        headings = [...sections.map((s) => ({ label: s.title, el: s.el, index: s.index })),
            ...headings.filter((h) => !h.posLine && h.index > first && !sections.some((s) => __fushiTocContains(s.el, h.el)))];
    }
    // 编号下面还有整行加粗的「a. …」「b. …」：编号当组名，字母行当组员。
    const lettered = sections.length ? [] : records.filter((rec) => !rec.run && rec.bold && /^[a-z][.．]\s*\S/.test(rec.norm) && rec.norm.length <= 60 && !inDetails(rec.el));
    if (lettered.length >= 2 && senses.length >= 1 && senses.every((s) => records[s.at].bold)) {
        const groups = senses.map((s) => ({ label: s.title, el: s.el, index: s.index }));
        senses = lettered.map((rec) => ({ label: __fushiTocClip(rec.norm), el: rec.el, index: rec.index, category: '' }));
        return { senses, headings: groups };
    }
    if (!sections.length && senses.length >= 2) {
        const kanji = __fushiTocKanjiGroups(records);
        headings = headings.filter((h) => !kanji.some((k) => k.index === h.index)).concat(kanji);
        headings = headings.concat(__fushiTocRestartHeadings(records, senses, headings, inDetails));
    }
    return { senses, headings };
}

function __fushiTocFromLayout(scan) {
    const collected = __fushiTocCollect(scan);
    const senses = collected.senses;
    let headings = collected.headings;
    // 搭配词典：全大写行（VERB + RUN、PREPOSITION）是组名，下面的加粗行是组员。
    const isCaps = (h) => /^[A-Z][A-Z +/.,…-]{2,}$/.test(h.label);
    const capsCount = headings.filter(isCaps).length;
    if (capsCount >= 2 && headings.length > capsCount * 1.5 && senses.length < headings.length) {
        const nodes = [];
        let group = null;
        for (const h of [...headings, ...senses].sort((a, b) => a.index - b.index)) {
            const node = { label: h.label, el: h.el, pos: h.pos || __fushiTocPosOf(h.label), children: [] };
            const top = isCaps(h) || h.posLine || !!h.num;
            if (top || !group) nodes.push(node); else { group.children.push(node); group.count = group.children.length; }
            if (top) group = isCaps(h) ? node : null;
        }
        return nodes.slice(0, FUSHI_TOC_MAX_NODES);
    }
    const leaf = (s) => ({ label: s.label, el: s.el, pos: __fushiTocPosOf(s.category || ''), children: [] });
    if (senses.length >= 2) {
        const withCategory = senses.filter((s) => s.category);
        const categories = [...new Set(withCategory.map((s) => s.category))];
        if (!headings.length && categories.length >= 2 && withCategory.length >= senses.length * 0.6) {
            // 按出现的标签归组并计数（N-COUNT / PHRASE / VERB、[類語] 这类）。
            const groups = new Map();
            let last = '';
            for (const s of senses) {
                const cat = s.category || last || categories[0];
                last = cat;
                if (!groups.has(cat)) groups.set(cat, []);
                groups.get(cat).push(s);
            }
            return [...groups].map(([cat, list]) => ({
                label: cat,
                el: list[0].el,
                pos: __fushiTocPosOf(cat),
                count: list.length,
                category: true,
                children: list.map(leaf),
            })).slice(0, FUSHI_TOC_MAX_NODES);
        }
        if (headings.length) {
            const nodes = [];
            const all = [...senses.map((s) => ({ s, index: s.index })), ...headings.map((h) => ({ h, index: h.index }))]
                .sort((a, b) => a.index - b.index);
            let group = null;
            for (const item of all) {
                if (item.h) {
                    // 「こと【琴・箏】」下一行才是「〔名〕」：词头行自己没有义项，两行合成一组。
                    if (group && !group.children.length && !group.line && item.h.posLine && __fushiTocIsPosWord(item.h.label.replace(/^[〔［(（【]|[〕］)）】]$/g, ''))) {
                        group.label = __fushiTocClip(group.label + ' ' + item.h.label);
                        group.pos = item.h.pos || group.pos;
                        continue;
                    }
                    group = { label: item.h.label, el: item.h.el, pos: item.h.pos || __fushiTocPosOf(item.h.label), children: [], line: item.h.posLine === true, group: true };
                    nodes.push(group);
                } else if (group) {
                    group.children.push(leaf(item.s));
                } else {
                    nodes.push(leaf(item.s));
                }
            }
            for (const n of nodes) if (n.children.length) n.count = n.children.length;
            // 词头行 / 总词性行下面紧跟更细的词性分组，自己一条义项也没有：不占一行。
            const firstFilled = nodes.findIndex((n) => n.children.length);
            return nodes.filter((n, i) => n.children.length || !n.group || !(n.line || i < firstFilled)).slice(0, FUSHI_TOC_MAX_NODES);
        }
        return senses.map(leaf).slice(0, FUSHI_TOC_MAX_NODES);
    }
    // 只写了词性、没有词头也没有释义的行（派生词的「noun」）：点了也不知道是什么。
    const named = headings.filter((h) => !(h.posLine && !h.tail && __fushiTocIsPosWord(h.label)));
    if (named.length >= 2) headings = named;
    if (headings.length < 2) {
        // 正文全折叠起来的词典：折叠条的标题就是目录。
        const folds = scan.records.filter((r) => r.el.tagName === 'SUMMARY' && r.norm && !/^\d+\s*(?:examples?|quotations?|件|例)$/i.test(r.norm));
        if (folds.length >= 2) return folds.slice(0, FUSHI_TOC_MAX_NODES).map((r) => ({ label: __fushiTocClip(r.norm), el: r.el, pos: __fushiTocPosOf(r.norm), children: [] }));
    }
    if (headings.length >= 2) {
        // 没有编号的词典（「vt. 拿, 取」一行一个词性）：只写词性等于没写，带上释义。
        return headings.map((h) => ({ label: h.tail ? __fushiTocClip(h.label + ' ' + h.tail) : h.label, el: h.el, pos: __fushiTocPosOf(h.label), children: [] }))
            .slice(0, FUSHI_TOC_MAX_NODES);
    }
    return null;
}

// 一本词典的目录：{ source: 'tags' | 'anchors' | 'layout' | '', nodes, flat, scan }。
function __fushiTocBuildBody(body, scanner) {
    const scanning = scanner || __fushiTocScanner(body);
    scanning.step();
    const scan = scanning.result;
    let source = '';
    let nodes = __fushiTocFromTags(body, scan);
    if (nodes) source = 'tags';
    if (!nodes) {
        nodes = __fushiTocFromAnchors(body, scan);
        if (nodes) source = 'anchors';
    }
    if (!nodes) {
        nodes = __fushiTocFromLayout(scan);
        if (nodes) source = 'layout';
    }
    nodes = nodes || [];
    const flat = [];
    const orderOf = (node) => {
        for (let n = node; n; n = n.parentNode) {
            if (scan.order.has(n)) return scan.order.get(n);
        }
        return Number.MAX_SAFE_INTEGER;
    };
    let id = 0;
    for (const n of nodes) {
        n.id = id++;
        n.parent = null;
        n.ctx = false;
        n.order = orderOf(n.el);
        flat.push(n);
        for (const c of n.children) {
            c.id = id++;
            c.parent = n;
            c.ctx = false;
            c.children = c.children || [];
            c.order = orderOf(c.el);
            flat.push(c);
        }
    }
    flat.sort((a, b) => a.order - b.order || (a.parent ? 1 : 0) - (b.parent ? 1 : 0));
    return { source, nodes, flat, scan };
}

// 短语与原句比对：短语按占位成分（sb / sth / ～ / 括号）切段，各段按顺序出现在原句里即算。
// 拉丁文按词边界找，词头那一段同时认本次查词的屈折形（matched，如 places）；短语至少两个词
// （拉丁文）或两个字（CJK），且不能就是词头本身。
function __fushiTocPhraseMatches(phrase, sentence, forms) {
    const p = String(phrase || '').toLowerCase().replace(/[‘’`]/g, "'").trim();
    if (!p || p.length > 80 || !sentence) return false;
    const parts = p.replace(FUSHI_TOC_PHRASE_GAP, '\u0000').split('\u0000')
        .map((s) => s.replace(/[\s,.;:!?"“”・·]+/g, ' ').trim())
        .filter(Boolean);
    if (!parts.length) return false;
    const joined = parts.join(' ');
    const latin = /[a-z]/.test(joined);
    const words = joined.split(/\s+/).filter(Boolean);
    if (latin ? words.length < 2 : joined.replace(/\s/g, '').length < 2) return false;
    const headForms = (forms || []).map((f) => String(f || '').toLowerCase()).filter(Boolean);
    if (headForms.includes(joined)) return false;
    const findWord = (needle, from) => {
        let at = sentence.indexOf(needle, from);
        while (at >= 0) {
            const before = at > 0 ? sentence[at - 1] : ' ';
            const after = sentence[at + needle.length] || ' ';
            if (!/[a-z0-9]/.test(before) && !/[a-z0-9]/.test(after)) return at;
            at = sentence.indexOf(needle, at + 1);
        }
        return -1;
    };
    let from = 0;
    for (const part of parts) {
        if (!latin) {
            const at = sentence.indexOf(part.replace(/\s+/g, ''), from);
            if (at < 0) return false;
            from = at + part.replace(/\s+/g, '').length;
            continue;
        }
        // 拉丁文：段内逐词找，词头那个词也认屈折形。
        for (const word of part.split(/\s+/)) {
            const candidates = headForms.includes(word) ? headForms : [word];
            let best = -1;
            let bestLen = 0;
            for (const c of candidates) {
                const at = findWord(c, from);
                if (at >= 0 && (best < 0 || at < best)) { best = at; bestLen = c.length; }
            }
            if (best < 0) return false;
            from = best + bestLen;
        }
    }
    return true;
}

// 黄点：节点词性 = 本次查词原形的词性，或节点范围内的加粗短语出现在原句里。
function __fushiTocApplyContext(toc, context) {
    if (!toc || !toc.flat.length) return;
    for (const n of toc.flat) { n.ctx = false; n.ctxReason = ''; }
    const pos = context && context.pos;
    const sentence = context && context.sentence;
    if (pos) {
        for (const n of toc.flat) {
            if (n.pos && n.pos === pos) { n.ctx = true; n.ctxReason = 'pos'; }
        }
    }
    if (sentence && toc.scan) {
        const ordered = toc.flat.slice().sort((a, b) => a.order - b.order);
        let k = -1;
        for (const rec of toc.scan.records) {
            while (k + 1 < ordered.length && ordered[k + 1].order <= rec.index) k++;
            if (k < 0) continue;
            for (const inl of rec.inlines) {
                if (!inl.bold) continue;
                if (__fushiTocPhraseMatches(inl.text, sentence, context.forms)) {
                    // 归到最深的那个节点（同一位置上叶子排在组后面）。
                    const node = ordered[k];
                    node.ctx = true;
                    node.ctxReason = 'phrase';
                    break;
                }
            }
        }
    }
    for (const n of toc.nodes) {
        if (n.children.some((c) => c.ctx)) n.ctxChild = true;
        else n.ctxChild = false;
    }
}

// 默认选中：与原句有关的节点里，短语命中优先于词性命中（更具体）；都没有就是当前位置。
function __fushiTocDefaultNode(toc) {
    if (!toc) return null;
    return toc.flat.find((n) => n.ctx && n.ctxReason === 'phrase') ||
        toc.flat.find((n) => n.ctx) || null;
}

// ---------- 词典块登记 ----------
var __fushiTocState = null;

function __fushiTocBlocks() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return [];
    const blocks = [];
    const entries = container.querySelectorAll('.entry');
    let entryOrdinal = 0;
    for (const entryEl of entries) {
        const rawIdx = entryEl.dataset ? entryEl.dataset.fushiEntryIdx : null;
        const entryIdx = rawIdx != null && rawIdx !== '' ? Number(rawIdx) : entryOrdinal;
        entryOrdinal++;
        const entry = window.lookupEntries && window.lookupEntries[entryIdx];
        const groups = entryEl.querySelectorAll('.glossary-section > .category-body > .glossary-group');
        for (const groupEl of groups) {
            const bodyEl = groupEl.querySelector('[data-dictionary]');
            const summaryEl = groupEl.querySelector('summary');
            if (!bodyEl || !summaryEl) continue;
            const dictName = bodyEl.getAttribute('data-dictionary') || '';
            blocks.push({
                key: entryIdx + '\u0000' + dictName,
                entryIdx,
                entryEl,
                entry,
                term: entry ? String(entry.expression || '') : '',
                dictName,
                displayName: __fushiDictDisplayName(dictName),
                groupEl,
                summaryEl,
                bodyEl,
            });
        }
    }
    return blocks;
}

function __fushiTocContextOf(block) {
    const entry = block.entry;
    const state = __fushiTocState;
    return {
        pos: __fushiTocLookupPos(entry),
        sentence: state && state.sentence ? state.sentence : '',
        forms: entry ? [entry.expression, entry.matched, entry.reading].filter(Boolean) : [],
    };
}

// 只读 DOM；位置条由调用方在一批都读完之后再写（__fushiTocDecorate）。
function __fushiTocBuild(block, scanner) {
    let toc;
    try {
        toc = __fushiTocBuildBody(block.bodyEl, scanner);
    } catch (e) {
        if (typeof window.__fushiReportCaughtError === 'function') window.__fushiReportCaughtError('toc.build', e);
        toc = { source: '', nodes: [], flat: [], scan: null };
    }
    __fushiTocApplyContext(toc, __fushiTocContextOf(block));
    block.groupEl.__fushiToc = toc;
    return toc;
}

function __fushiTocOf(block) {
    if (!block) return null;
    if (block.groupEl.__fushiToc) return block.groupEl.__fushiToc;
    const toc = __fushiTocBuild(block);
    __fushiTocDecorate(block, toc);
    return toc;
}

// 查词弹窗目录 + 内容内搜索总开关（BUG-6244：暂时隐藏，避免首次打开遍历 DOM 建目录卡顿与滚动粘顶错位）。
// 默认关闭；单测如需验证内部逻辑可显式置 window.__fushiTocFeatureEnabled = true。
// 注意函数名不可与 window.__fushiTocFeatureEnabled 同名，否则浏览器顶层作用域下赋值会覆盖函数自身。
function __fushiIsTocFeatureEnabled() {
    return window.__fushiTocFeatureEnabled === true;
}

// 样式表按 <html> 上的这个类开粘顶标题。必须在正文进 DOM 之前挂好（renderPopup 开头）：
// 正文在场时再加，祖先选择器让整页几万个节点重算一次样式（实测约 1 秒）。
function __fushiTocSyncEnabledClass() {
    const root = document.documentElement;
    if (root && root.classList) root.classList.toggle('fushi-toc-enabled', __fushiIsTocFeatureEnabled());
}

// 原句：宿主声明接得出当前句时问一次（与「复制当前句」同一来源，不写剪贴板）；应用外查词窗
// 的源文本条直接有字。拿不到就只有词性规则。
function __fushiTocLoadSentence(generation) {
    const state = __fushiTocState;
    if (!state || state.sentenceRequested) return;
    state.sentenceRequested = true;
    const apply = (text) => {
        if (!__fushiTocState || __fushiTocState.generation !== generation) return;
        const s = String(text || '').toLowerCase().replace(/[‘’`]/g, "'").replace(/\s+/g, ' ').trim();
        if (!s) return;
        __fushiTocState.sentence = s;
        for (const block of __fushiTocBlocks()) {
            const toc = block.groupEl.__fushiToc;
            if (!toc) continue;
            __fushiTocApplyContext(toc, __fushiTocContextOf(block));
        }
    };
    if (typeof window.__fushiLookupSentence === 'string' && window.__fushiLookupSentence) {
        apply(window.__fushiLookupSentence);
        return;
    }
    const strip = window.__fushiSourceStrip;
    if (strip && Array.isArray(strip.chars) && strip.chars.length) {
        apply(strip.chars.join(''));
        return;
    }
    if (window.__fushiLookupSentenceHost === true && fushiHasBridge('lookupSentence') &&
        window.flutter_inappwebview && typeof window.flutter_inappwebview.callHandler === 'function') {
        try {
            Promise.resolve(__fushiPopupBridge.callHandler('lookupSentence'))
                .then((text) => { if (typeof text === 'string') apply(text); }, () => {});
        } catch (_) { /* 桥不可用：只用词性规则 */ }
    }
}

// 首屏渲染完成后空闲时建：每个空闲片最多扫 8 ms（requestIdleCallback 给的剩余时间更短就按
// 它），超时就让出，下一片从停下的那一块接着扫（一本之内也能停）。位置条等全部扫完
// 再一次写进去。
const FUSHI_TOC_IDLE_BUDGET_MS = 8;

function __fushiTocSchedule() {
    if (!__fushiIsTocFeatureEnabled()) return;
    __fushiTocSyncEnabledClass();
    const generation = window._renderGeneration;
    if (!__fushiTocState || __fushiTocState.generation !== generation) {
        __fushiTocState = { generation, sentence: '', sentenceRequested: false };
    }
    __fushiTocWatchScroll();
    __fushiTocLoadSentence(generation);
    // 搜索条在长词条分块渲染期间就开了：后续块（含往已有词典块里追加的分块）到齐后，
    // 文字流缓存作废、按新正文重算命中，停在原来那处。
    const find = __fushiFind;
    if (find) {
        find.flowGen++;
        if (find.query) {
            __fushiFindRun({ keepIndex: true });
        } else {
            find.blocks = __fushiTocBlocks();
            __fushiFindUpdateBar();
        }
    }
    __fushiTocState.blocks = null;
    if (__fushiTocState.pending) return;
    __fushiTocState.pending = true;
    const whenIdle = typeof requestIdleCallback === 'function'
        ? (fn) => requestIdleCallback(fn, { timeout: 800 })
        : (fn) => setTimeout(fn, 48);
    // 总目录菜单开着、还有行在等：不等空闲时段，让出一次主线程就接着扫（渲染尾批还没完时
    // 没有可扫的，照旧等空闲）。菜单刚打开时由 kick 改排，先前排下的那次作废。
    let ticket = 0;
    const next = () => {
        const mine = ++ticket;
        const run = (deadline) => { if (mine === ticket) step(deadline); };
        if (__fushiTocMenuWaiting() && !window._renderInProgress) scheduleRenderTail(run);
        else whenIdle(run);
    };
    __fushiTocState.kick = next;
    const now = () => (typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now());
    let queue = [];
    let scanner = null;
    const built = [];
    const step = (deadline) => {
        const state = __fushiTocState;
        if (!state || state.generation !== generation || generation !== window._renderGeneration) return;
        if (window._renderInProgress) { next(); return; }
        const until = now() + FUSHI_TOC_IDLE_BUDGET_MS;
        // 空闲额度最多 50 ms，全用掉的话这期间的点按 / 滚动要等：两个上限取小的。
        const timeLeft = deadline && typeof deadline.timeRemaining === 'function' && !deadline.didTimeout
            ? () => now() < until && deadline.timeRemaining() > 1
            : () => now() < until;
        // 本片建好的，片末一次写进开着的菜单（片内只读不写）。
        const fresh = [];
        const pause = () => { __fushiTocMenuFill(fresh); next(); };
        for (;;) {
            if (!queue.length) {
                queue = __fushiTocBlocks().filter((b) => !b.groupEl.__fushiToc);
                if (!queue.length) break;
            }
            const block = queue[0];
            // 目录菜单先开的话这一本可能已经建好了。
            if (!block.groupEl.__fushiToc) {
                if (!scanner) scanner = __fushiTocScanner(block.bodyEl);
                if (!scanner.step(timeLeft)) { pause(); return; }
                __fushiTocBuild(block, scanner);
                built.push(block);
                fresh.push(block);
            }
            scanner = null;
            queue.shift();
            if (!timeLeft()) { pause(); return; }
        }
        for (const block of built) __fushiTocDecorate(block, block.groupEl.__fushiToc);
        __fushiTocMenuFill(fresh);
        state.pending = false;
        state.blocks = __fushiTocBlocks();
        __fushiTocUpdateCrumbs();
    };
    next();
}

// 换词（renderPopup）：菜单、搜索条属于上一轮结果，一律收掉。
function __fushiTocReset() {
    __fushiLemma = null;
    __fushiTocCloseMenu();
    __fushiFindClose({ keepPosition: false });
    __fushiTocState = null;
}

// ---------- 标题行位置条 ----------
function __fushiTocNodePath(node) {
    if (!node) return '';
    return node.parent ? node.parent.label + ' › ' + node.label : node.label;
}

function __fushiTocDecorate(block, toc) {
    const summary = block.summaryEl;
    let crumb = summary.querySelector ? summary.querySelector('.fushi-toc-crumb') : null;
    if (!toc.flat.length) {
        if (crumb) crumb.remove();
        return;
    }
    // 标题行多了位置条：词典名不再折行挤成几截，由位置条先让（见 popup.css）。
    if (summary.classList) summary.classList.add('fushi-toc-labelled');
    if (!crumb) {
        crumb = el('span', { className: 'fushi-toc-crumb' });
        crumb.setAttribute('role', 'button');
        crumb.setAttribute('aria-haspopup', 'menu');
        crumb.setAttribute('aria-expanded', 'false');
        crumb.title = __fushiTocText('DictMenuTitle', 'Contents of {name}', { name: block.displayName });
        crumb.appendChild(el('span', { className: 'fushi-toc-crumb-text' }));
        crumb.appendChild(el('span', { className: 'fushi-toc-crumb-caret', 'aria-hidden': 'true' }));
        // 不让按下进入 <summary> 的长按选词典 / 开合，也不让节点拿鼠标焦点（BUG-2447）。
        const swallow = (e) => { if (e) e.stopPropagation(); };
        crumb.addEventListener('mousedown', (e) => { swallow(e); if (e && e.button === 0) e.preventDefault(); });
        crumb.addEventListener('touchstart', swallow, { passive: true });
        crumb.addEventListener('touchend', swallow);
        crumb.addEventListener('click', (e) => {
            if (e) { e.preventDefault(); e.stopPropagation(); }
            const fresh = __fushiTocBlocks().find((b) => b.groupEl === block.groupEl) || block;
            __fushiTocOpenDictMenu(fresh, crumb);
        });
        const name = summary.querySelector('.dict-name');
        if (name && name.nextSibling) summary.insertBefore(crumb, name.nextSibling);
        else summary.appendChild(crumb);
        if (__fushiPopupReducedMotion()) crumb.classList.add('no-motion');
    }
    crumb.__fushiTocCurrent = null;
    __fushiTocSetCrumb(crumb, toc.flat[0]);
}

function __fushiTocSetCrumb(crumb, node) {
    if (!crumb || crumb.__fushiTocCurrent === node) return;
    crumb.__fushiTocCurrent = node;
    const text = crumb.querySelector('.fushi-toc-crumb-text');
    if (text) text.textContent = __fushiTocNodePath(node);
}

// 滚动容器的可见区（getBoundingClientRect 空间）。文档滚动时底边按宿主注入的可见高度与
// visualViewport（手机软键盘弹起）收缩，免得把目标滚到键盘下面。
function __fushiTocViewport(scroller) {
    let top = 0;
    let bottom = __fushiVisibleViewportHeight();
    if (!__fushiIsDocScroller(scroller) && typeof scroller.getBoundingClientRect === 'function') {
        const r = scroller.getBoundingClientRect();
        top = r.top;
        bottom = r.bottom;
    }
    const vv = window.visualViewport;
    if (vv && vv.height > 0) bottom = Math.min(bottom, (vv.offsetTop || 0) + vv.height);
    return { top, bottom };
}

// 滚动量（scrollTop / scrollBy / scrollHeight）的 1 单位 = 几个客户区（视觉）px：文档
// 自己滚时视口滚动框就按视觉 px 计；扩展里滚的是带 zoom 的 shadow 宿主，按未乘 zoom 的
// layout px 计（Chromium 实测）。
function __fushiTocScrollUnit(scroller) {
    return __fushiIsDocScroller(scroller) ? 1 : __fushiPopupContentZoom();
}

// 粘顶层的总高（layout px）：搜索条（开着时）+ 本词典的标题行。
function __fushiTocStickyOffset(block) {
    const bar = __fushiFind && __fushiFind.bar;
    const barH = bar && bar.isConnected ? (bar.offsetHeight || 0) : 0;
    const head = block && block.summaryEl ? (block.summaryEl.offsetHeight || 0) : 0;
    return barH + head;
}

function __fushiTocUpdateCrumbs() {
    // 每个滚动帧都来：建完目录后的登记表直接复用（有新块到达时 __fushiTocSchedule 作废它）。
    const blocks = (__fushiTocState && __fushiTocState.blocks) || __fushiTocBlocks();
    if (!blocks.length) return;
    const scroller = __fushiPopupScroller();
    const view = __fushiTocViewport(scroller);
    const z = __fushiPopupContentZoom();
    __fushiUpdateStuckHeaders();
    // 先读完全部几何再改文字：边读边写会让每张卡都重新排版一次。
    const updates = [];
    for (const block of blocks) {
        const g = __fushiClientRect(block.groupEl);
        const toc = block.groupEl.__fushiToc;
        const crumb = block.summaryEl.querySelector ? block.summaryEl.querySelector('.fushi-toc-crumb') : null;
        if (!toc || !crumb || !toc.flat.length || !block.groupEl.open) continue;
        if (g.bottom < view.top || g.top > view.bottom) continue;
        const line = Math.max(view.top, g.top) + __fushiTocStickyOffset(block) * z + 2 * z;
        const flat = toc.flat;
        // 节点按文档序排，同一张卡里纵坐标单调：二分找最后一个起点在线上方的节点。
        let lo = 0;
        let hi = flat.length - 1;
        let found = 0;
        while (lo <= hi) {
            const mid = (lo + hi) >> 1;
            const r = __fushiClientRect(flat[mid].el);
            if (r.top <= line) { found = mid; lo = mid + 1; } else hi = mid - 1;
        }
        updates.push([crumb, flat[found]]);
    }
    for (const [crumb, node] of updates) __fushiTocSetCrumb(crumb, node);
}

var __fushiTocScrollRaf = 0;
function __fushiTocOnScroll(e) {
    if (__fushiTocMenu && e && e.target && __fushiTocMenu.menu &&
        (e.target === __fushiTocMenu.menu || __fushiTocContains(__fushiTocMenu.menu, e.target))) return;
    if (__fushiTocMenu && !__fushiTocMenu.keepOnScroll) __fushiTocCloseMenu();
    if (__fushiTocScrollRaf || typeof requestAnimationFrame !== 'function') return;
    __fushiTocScrollRaf = requestAnimationFrame(() => {
        __fushiTocScrollRaf = 0;
        __fushiTocUpdateCrumbs();
    });
}

function __fushiTocWatchScroll() {
    if (typeof window.addEventListener === 'function' && !window.__fushiTocScrollWatched) {
        window.__fushiTocScrollWatched = true;
        window.addEventListener('scroll', __fushiTocOnScroll, { capture: true, passive: true });
        window.addEventListener('resize', () => __fushiTocCloseMenu());
        if (window.visualViewport && typeof window.visualViewport.addEventListener === 'function') {
            window.visualViewport.addEventListener('resize', __fushiFindKeepCurrentVisible);
        }
        // 展开 / 收起一本词典：位置条跟着重算（toggle 不冒泡，捕获阶段收）。
        if (typeof document.addEventListener === 'function') {
            document.addEventListener('toggle', __fushiTocOnToggle, true);
        }
    }
    const rootNode = __fushiRootNode();
    if (rootNode && rootNode !== document && !rootNode.__fushiTocScrollWatched &&
        typeof rootNode.addEventListener === 'function') {
        rootNode.__fushiTocScrollWatched = true;
        rootNode.addEventListener('scroll', __fushiTocOnScroll, { capture: true, passive: true });
        rootNode.addEventListener('toggle', __fushiTocOnToggle, true);
    }
}

function __fushiTocOnToggle(e) {
    const t = e && e.target;
    if (!t || !t.classList || !t.classList.contains('glossary-group')) return;
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(__fushiTocUpdateCrumbs);
}

// ---------- 跳转 ----------
function __fushiTocEnsureVisible(target) {
    // 折起的词典先展开；按需渲染的切块 / 尾批词条先转回普通渲染，免得按预估高度跳偏。
    for (let n = target; n; n = n.parentElement) {
        if (n.tagName === 'DETAILS' && !n.open) n.open = true;
        if (n.classList && n.classList.contains('fushi-lazy-chunk')) __fushiReleaseLazyChunk(n);
        if (n.classList && n.classList.contains('fushi-lazy-entry')) __fushiUnlazyEntry(n);
        if (n.classList && n.classList.contains('fushi-find-folded')) __fushiFindUnfoldEl(n);
    }
}

function __fushiTocScrollTo(target, offset, opts) {
    if (!target || typeof target.getBoundingClientRect !== 'function') return;
    const scroller = __fushiPopupScroller();
    const view = __fushiTocViewport(scroller);
    const rect = __fushiClientRect(target);
    const top = (offset || 0) * __fushiPopupContentZoom();
    const align = opts && opts.align === 'center';
    let delta = rect.top - view.top - top - 6;
    if (align) delta = rect.top - view.top - Math.max(top, (view.bottom - view.top) / 3);
    delta /= __fushiTocScrollUnit(scroller);
    if (Math.abs(delta) < 1) return;
    __fushiBeginReadingJump();
    // 改宽后的守位期里，途中的内容一滚到就从占位换成真实高度，平滑滚动走完的是旧距离、停不到
    // 目标上：这时瞬时跳到，再以目标为阅读位置守住。
    const instant = __fushiRelazySettling || __fushiPopupReducedMotion() || !!(opts && opts.instant);
    const host = __fushiIsDocScroller(scroller) ? window : scroller;
    try {
        host.scrollBy({ top: delta, behavior: instant ? 'instant' : 'smooth' });
    } catch (_) {
        scroller.scrollTop += delta;
    }
    if (instant) __fushiAnchorJumpTarget((opts && opts.anchorEl) || target);
}

function __fushiTocFlash(target) {
    let box = target;
    // 空锚点没有盒子：闪它所在的块。
    while (box && box.parentElement && typeof box.getBoundingClientRect === 'function') {
        const r = box.getBoundingClientRect();
        if (r.height > 0 && r.width > 0) break;
        box = box.parentElement;
    }
    if (!box || !box.classList || __fushiPopupReducedMotion()) return;
    box.classList.remove('fushi-toc-flash');
    void box.offsetWidth;
    box.classList.add('fushi-toc-flash');
    setTimeout(() => { if (box.classList) box.classList.remove('fushi-toc-flash'); }, 1300);
}

function __fushiTocJump(block, node) {
    const target = node ? node.el : block.groupEl;
    __fushiTocEnsureVisible(target);
    const go = () => {
        __fushiTocScrollTo(target, node ? __fushiTocStickyOffset(block) : (__fushiFind && __fushiFind.bar ? __fushiFind.bar.offsetHeight || 0 : 0));
        __fushiTocFlash(node ? target : block.groupEl);
        const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
        if (crumb && node) __fushiTocSetCrumb(crumb, node);
    };
    // 展开 / 转回普通渲染后的几何下一帧才准。
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => requestAnimationFrame(go));
    else go();
}

// ---------- 菜单（单本目录 / 总目录 / 搜索范围共用） ----------
var __fushiTocMenu = null;

function __fushiTocSkinOf(node) {
    const html = document.documentElement;
    const container = __fushiContainer();
    const has = (cls) => (html && html.classList && html.classList.contains(cls)) ||
        !!(container && container.classList && container.classList.contains(cls));
    if (has('eink')) node.classList.add('is-eink');
    else if (has('fushi-apple')) node.classList.add('is-apple');
    else if (has('fushi-m3e')) node.classList.add('is-m3e');
    if (has('fushi-touch')) node.classList.add('is-touch');
    if (__fushiPopupReducedMotion()) node.classList.add('no-motion');
}

function __fushiTocCloseMenu() {
    const state = __fushiTocMenu;
    if (!state) return;
    __fushiTocMenu = null;
    document.removeEventListener('pointerdown', state.onDocPointerDown, true);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    if (state.anchor && state.anchor.setAttribute) state.anchor.setAttribute('aria-expanded', 'false');
    const menu = state.menu;
    menu.classList.remove('visible');
    setTimeout(() => { if (menu.parentNode) menu.parentNode.removeChild(menu); }, 180);
}

function __fushiTocMenuItems(menu) {
    return Array.from(menu.querySelectorAll('.fushi-toc-row[data-focusable="1"]'));
}

function __fushiTocMenuFocus(menu, row) {
    if (!row) return;
    for (const r of __fushiTocMenuItems(menu)) r.setAttribute('tabindex', r === row ? '0' : '-1');
    try { row.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    // 只滚菜单自身，不带动背后的弹窗。
    const list = menu.querySelector('.fushi-toc-list') || menu;
    if (typeof row.offsetTop === 'number' && list.clientHeight) {
        const top = row.offsetTop - list.offsetTop;
        if (top < list.scrollTop) list.scrollTop = top - 8;
        else if (top + row.offsetHeight > list.scrollTop + list.clientHeight) list.scrollTop = top + row.offsetHeight - list.clientHeight + 8;
    }
    if (__fushiTocMenu) __fushiTocMenu.focused = row;
}

function __fushiTocMenuMove(step) {
    const state = __fushiTocMenu;
    if (!state) return false;
    const items = __fushiTocMenuItems(state.menu);
    if (!items.length) return false;
    const at = items.indexOf(state.focused);
    const next = items[at < 0 ? (step > 0 ? 0 : items.length - 1) : Math.max(0, Math.min(items.length - 1, at + step))];
    __fushiTocMenuFocus(state.menu, next);
    return true;
}

function __fushiTocMenuKeyDown(e) {
    const state = __fushiTocMenu;
    if (!state) return;
    const items = __fushiTocMenuItems(state.menu);
    const at = items.indexOf(state.focused);
    const row = at >= 0 ? items[at] : null;
    switch (e.key) {
        case 'ArrowDown': __fushiTocMenuMove(1); break;
        case 'ArrowUp': __fushiTocMenuMove(-1); break;
        case 'Home': __fushiTocMenuFocus(state.menu, items[0]); break;
        case 'End': __fushiTocMenuFocus(state.menu, items[items.length - 1]); break;
        case 'ArrowRight':
            if (row && row.__fushiToggle && row.getAttribute('aria-expanded') === 'false') row.__fushiToggle(true);
            break;
        case 'ArrowLeft':
            if (row && row.__fushiToggle && row.getAttribute('aria-expanded') === 'true') row.__fushiToggle(false);
            else if (row && row.__fushiParentRow) __fushiTocMenuFocus(state.menu, row.__fushiParentRow);
            break;
        case 'Enter':
        case ' ':
            if (row && row.__fushiActivate) row.__fushiActivate();
            break;
        case 'Escape':
        case 'Esc':
        case 'Tab':
            __fushiTocCloseMenu();
            break;
        default:
            return;
    }
    e.preventDefault();
    e.stopPropagation();
}

// 菜单行：{ kind: 'header' | 'item' | 'action' | 'sep', label, level, meta, chip, chipGuess,
//          ctx, current, expandable, expanded, onActivate, onToggle, kbd, children }
function __fushiTocRenderRows(list, rows, parentRow) {
    for (const spec of rows) {
        if (spec.kind === 'sep') {
            list.appendChild(el('div', { className: 'fushi-toc-sep', role: 'separator' }));
            continue;
        }
        const row = el('div', { className: 'fushi-toc-row fushi-toc-' + spec.kind });
        if (spec.kind === 'header') {
            row.setAttribute('role', 'presentation');
        } else {
            row.setAttribute('role', 'menuitem');
            row.setAttribute('data-focusable', '1');
            row.setAttribute('tabindex', '-1');
        }
        if (spec.level) row.classList.add('level-' + spec.level);
        if (spec.ctx) row.classList.add('is-ctx');
        if (spec.ctxChild) row.classList.add('has-ctx');
        if (spec.current) { row.classList.add('is-current'); row.setAttribute('aria-current', 'true'); }
        if (spec.dim) row.classList.add('is-dim');
        if (spec.icon) row.appendChild(el('span', { className: 'fushi-toc-icon', innerHTML: iconSvg(spec.icon) }));
        if (spec.kind !== 'header') row.appendChild(el('span', { className: 'fushi-toc-dot', 'aria-hidden': 'true' }));
        row.appendChild(el('span', { className: 'fushi-toc-label', textContent: spec.label }));
        if (spec.chip) {
            const chip = el('span', { className: 'fushi-toc-chip' + (spec.chipGuess ? ' is-guess' : ''), textContent: spec.chip });
            row.appendChild(chip);
        }
        if (spec.meta) row.appendChild(el('span', { className: 'fushi-toc-meta', textContent: spec.meta }));
        if (spec.kbd && !document.documentElement.classList.contains('fushi-touch')) {
            row.appendChild(el('kbd', { className: 'fushi-toc-kbd', textContent: spec.kbd }));
        }
        if (spec.ctx) row.title = __fushiTocText('ContextHint', 'Related to the sentence');
        let childBox = null;
        if (spec.expandable) {
            const caret = el('span', { className: 'fushi-toc-expander', 'aria-hidden': 'true' });
            row.appendChild(caret);
            row.setAttribute('aria-expanded', spec.expanded ? 'true' : 'false');
            childBox = el('div', { className: 'fushi-toc-children', role: 'group' });
            const fill = () => {
                if (childBox.__filled) return;
                childBox.__filled = true;
                __fushiTocRenderRows(childBox, typeof spec.children === 'function' ? spec.children() : (spec.children || []), row);
            };
            row.__fushiToggle = (open) => {
                const want = open === undefined ? row.getAttribute('aria-expanded') !== 'true' : !!open;
                if (want) fill();
                row.setAttribute('aria-expanded', want ? 'true' : 'false');
                childBox.classList.toggle('is-open', want);
            };
            caret.addEventListener('click', (e) => { e.stopPropagation(); row.__fushiToggle(); });
            if (spec.expanded) { fill(); childBox.classList.add('is-open'); }
        }
        if (spec.onActivate || spec.expandable) {
            row.__fushiActivate = () => {
                if (spec.onActivate) spec.onActivate();
                else row.__fushiToggle();
            };
            row.addEventListener('click', (e) => { e.stopPropagation(); row.__fushiActivate(); });
        }
        row.__fushiParentRow = parentRow || null;
        row.__fushiSpec = spec;
        list.appendChild(row);
        if (childBox) list.appendChild(childBox);
    }
}

function __fushiTocPositionMenu(menu, anchor) {
    const s = menu.style;
    s.transform = 'none';
    s.maxHeight = '';
    s.right = 'auto';
    s.bottom = 'auto';
    s.left = '0px';
    s.top = '0px';
    const origin = menu.getBoundingClientRect();
    s.left = '100px';
    s.top = '100px';
    const probe = menu.getBoundingClientRect();
    const sx = (probe.left - origin.left) / 100 || 1;
    const sy = (probe.top - origin.top) / 100 || 1;
    s.left = '0px';
    s.top = '0px';
    const bounds = audioMenuBounds(menu, origin);
    const margin = 8;
    s.maxWidth = Math.max(200, Math.min(400 * sx, bounds.right - bounds.left - margin * 2) / sx) + 'px';
    const size = menu.getBoundingClientRect();
    const a = anchor && typeof anchor.getBoundingClientRect === 'function'
        ? anchor.getBoundingClientRect()
        : { left: bounds.left + margin, right: bounds.right - margin, top: bounds.top, bottom: bounds.top + 4 };
    const place = computeAudioMenuPlacement(a, size.width, size.height, bounds, 6, margin);
    s.maxHeight = (place.maxHeight / sy) + 'px';
    s.left = ((place.left - origin.left) / sx) + 'px';
    s.top = ((place.top - origin.top) / sy) + 'px';
    s.transformOrigin = (place.originX / sx) + 'px ' + (place.placement === 'below' ? '0' : '100%');
    s.transform = '';
    menu.dataset.placement = place.placement;
}

function __fushiTocOpenMenu(anchor, spec) {
    __fushiTocCloseMenu();
    if (typeof __fushiHideButtonTip === 'function') __fushiHideButtonTip();
    const menu = el('div', { className: 'fushi-toc-menu' });
    menu.setAttribute('role', 'menu');
    if (spec.ariaLabel) menu.setAttribute('aria-label', spec.ariaLabel);
    applyAudioMenuTheme(menu);
    __fushiTocSkinOf(menu);
    if (spec.title) {
        const head = el('div', { className: 'fushi-toc-title' });
        head.appendChild(el('span', { className: 'fushi-toc-title-text', textContent: spec.title }));
        if (spec.titleChip) head.appendChild(el('span', { className: 'fushi-toc-chip' + (spec.titleChipGuess ? ' is-guess' : ''), textContent: spec.titleChip }));
        menu.appendChild(head);
    }
    const list = el('div', { className: 'fushi-toc-list' });
    menu.appendChild(list);
    __fushiTocRenderRows(list, spec.rows, null);
    if (spec.footer && spec.footer.length) {
        menu.appendChild(el('div', { className: 'fushi-toc-sep', role: 'separator' }));
        const foot = el('div', { className: 'fushi-toc-foot' });
        __fushiTocRenderRows(foot, spec.footer, null);
        menu.appendChild(foot);
    }
    menu.addEventListener('keydown', __fushiTocMenuKeyDown);
    menu.addEventListener('click', (e) => e.stopPropagation());
    menu.addEventListener('contextmenu', (e) => { e.preventDefault(); e.stopPropagation(); });
    menu.addEventListener('focusin', (e) => {
        const row = e.target && e.target.closest ? e.target.closest('.fushi-toc-row[data-focusable="1"]') : null;
        if (row && __fushiTocMenu) __fushiTocMenu.focused = row;
    });
    __fushiAudioMenuMount().appendChild(menu);
    const onDocPointerDown = (e) => {
        const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
        if (path.includes(menu) || (anchor && path.includes(anchor)) || __fushiTocContains(menu, e.target)) return;
        __fushiTocCloseMenu();
    };
    document.addEventListener('pointerdown', onDocPointerDown, true);
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    __fushiTocMenu = { menu, anchor, onDocPointerDown, focused: null, keepOnScroll: false, kind: spec.kind };
    if (anchor && anchor.setAttribute) anchor.setAttribute('aria-expanded', 'true');
    __fushiTocPositionMenu(menu, anchor);
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => menu.classList.add('visible'));
    else menu.classList.add('visible');
    const rows = __fushiTocMenuItems(menu);
    const initial = rows.find((r) => r.__fushiSpec && r.__fushiSpec.focus) || rows.find((r) => r.classList.contains('is-current')) || rows[0];
    __fushiTocMenuFocus(menu, initial);
    return menu;
}

function __fushiTocNodeRows(block, toc, current, onPick) {
    const rows = [];
    const counted = (n) => n.count && n.children.length
        ? __fushiTocText('ItemCount', '{count} items', { count: n.count }) : '';
    const def = __fushiTocDefaultNode(toc);
    for (const n of toc.nodes) {
        rows.push({
            kind: 'item', level: 1, label: n.label, meta: counted(n), ctx: n.ctx, ctxChild: n.ctxChild,
            current: n === current, focus: n === def,
            onActivate: () => onPick(n),
        });
        for (const c of n.children) {
            rows.push({
                kind: 'item', level: 2, label: c.label, ctx: c.ctx,
                current: c === current, focus: c === def,
                onActivate: () => onPick(c),
            });
        }
    }
    return rows;
}

function __fushiTocSourceLabel(source) {
    if (source === 'tags') return __fushiTocText('SourceTags', 'Dictionary tags');
    if (source === 'anchors') return __fushiTocText('SourceAnchors', 'Built-in structure');
    if (source === 'layout') return __fushiTocText('SourceLayout', 'Inferred from layout');
    return '';
}

function __fushiTocOpenDictMenu(block, anchor) {
    const toc = __fushiTocOf(block);
    if (!toc || !toc.flat.length) return false;
    const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
    const current = crumb ? crumb.__fushiTocCurrent : null;
    const pick = (node) => { __fushiTocCloseMenu(); __fushiTocJump(block, node); };
    __fushiTocOpenMenu(anchor || crumb || block.summaryEl, {
        kind: 'dict',
        title: __fushiTocText('DictMenuTitle', 'Contents of {name}', { name: block.displayName }),
        titleChip: __fushiTocSourceLabel(toc.source),
        titleChipGuess: toc.source === 'layout',
        ariaLabel: block.displayName,
        rows: __fushiTocNodeRows(block, toc, current, pick),
        footer: [{
            kind: 'action', icon: 'search',
            label: __fushiTocText('SearchInDict', 'Search in this dictionary…'),
            onActivate: () => {
                __fushiTocCloseMenu();
                __fushiFindOpen({ kind: 'dict', entryIdx: block.entryIdx, dictName: block.dictName });
            },
        }],
    });
    return true;
}

// 总目录里一本词典的一行。目录还没建好（block.groupEl.__fushiToc 不在）时先只有词典名，
// 点它照样能跳过去；建好后由 __fushiTocMenuFill 换成完整的一行。
function __fushiTocDictRow(block, expanded) {
    const toc = block.groupEl.__fushiToc;
    const jump = () => { __fushiTocCloseMenu(); __fushiTocJump(block, null); };
    if (!toc) {
        return { kind: 'item', level: 1, label: block.displayName, meta: '…', pendingGroup: block.groupEl, onActivate: jump };
    }
    const hasNodes = toc.flat.length > 0;
    return {
        kind: 'item', level: 1, label: block.displayName,
        meta: hasNodes ? String(toc.nodes.length) : __fushiTocText('NoStructure', 'No structure'),
        // 每本词典的目录从哪来（词典标签 / 自带结构 / 排版推测），推测的用另一种底色。
        chip: hasNodes ? __fushiTocSourceLabel(toc.source) : '',
        chipGuess: toc.source === 'layout',
        dim: !hasNodes,
        ctxChild: !!__fushiTocDefaultNode(toc),
        expandable: hasNodes,
        expanded,
        onActivate: jump,
        children: hasNodes ? () => {
            const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
            return __fushiTocNodeRows(block, toc, crumb ? crumb.__fushiTocCurrent : null,
                (node) => { __fushiTocCloseMenu(); __fushiTocJump(block, node); })
                .map((r) => Object.assign(r, { level: r.level + 1, focus: expanded && r.focus }));
        } : null,
    };
}

function __fushiTocHasDefault(block) {
    const toc = block.groupEl.__fushiToc;
    return !!(toc && __fushiTocDefaultNode(toc));
}

// 菜单立即打开，不等目录建完：大词条全部建完要一两秒（逐元素读计算样式），同步补建就是
// 点一下卡一两秒。没建好的行先占位，后台加急补。
function __fushiTocOpenAllMenu(anchor) {
    if (!__fushiIsTocFeatureEnabled()) return false;
    __fushiTocSyncEnabledClass();
    const blocks = __fushiTocBlocks();
    if (!blocks.length) return false;
    const multiEntry = new Set(blocks.map((b) => b.entryIdx)).size > 1;
    const rows = [{
        kind: 'action', icon: 'search',
        kbd: __fushiTocKeyHint('find'),
        label: __fushiTocText('SearchInContent', 'Search in content…'),
        onActivate: () => { __fushiTocCloseMenu(); __fushiFindOpen({ kind: 'all' }); },
    }, { kind: 'sep' }];
    let lastEntry = null;
    const waiting = new Map();
    // 默认展开第一本有「当前义项」的；它前面还有没建好的时先不展开，等补建时再定。
    const firstOpen = blocks.find((b) => !b.groupEl.__fushiToc || __fushiTocHasDefault(b));
    for (const block of blocks) {
        if (multiEntry && block.entryIdx !== lastEntry) {
            rows.push({ kind: 'header', label: block.term || '—' });
        }
        lastEntry = block.entryIdx;
        if (!block.groupEl.__fushiToc) waiting.set(block.groupEl, block);
        rows.push(__fushiTocDictRow(block, block === firstOpen && __fushiTocHasDefault(block)));
    }
    const menu = __fushiTocOpenMenu(anchor, {
        kind: 'all',
        title: __fushiTocText('AllMenuTitle', 'Contents'),
        ariaLabel: __fushiTocText('AllMenuTitle', 'Contents'),
        rows,
    });
    if (!waiting.size) return true;
    const state = __fushiTocMenu;
    state.waiting = waiting;
    state.initialFocus = state.focused;
    state.autoExpand = !!firstOpen && !firstOpen.groupEl.__fushiToc;
    state.blocks = blocks;
    // 用户已经在菜单里操作了，就不再替他展开、挪焦点。
    const touched = () => { state.autoExpand = false; };
    menu.addEventListener('pointerdown', touched, true);
    menu.addEventListener('wheel', touched, { capture: true, passive: true });
    menu.addEventListener('keydown', touched, true);
    if (__fushiTocState && __fushiTocState.pending) __fushiTocState.kick();
    else if (!window._renderInProgress) __fushiTocSchedule();
    return true;
}

function __fushiTocMenuWaiting() {
    return !!(__fushiTocMenu && __fushiTocMenu.waiting && __fushiTocMenu.waiting.size);
}

// 刚建好的几本写进开着的总目录菜单：整行替换，焦点与滚动位置不动。
function __fushiTocMenuFill(built) {
    if (!built.length || !__fushiTocMenuWaiting()) return;
    const state = __fushiTocMenu;
    const rowOf = new Map();
    for (const row of __fushiTocMenuItems(state.menu)) {
        if (row.__fushiSpec && row.__fushiSpec.pendingGroup) rowOf.set(row.__fushiSpec.pendingGroup, row);
    }
    let expandedRow = null;
    for (const { groupEl } of built) {
        const block = state.waiting.get(groupEl);
        const old = rowOf.get(groupEl);
        state.waiting.delete(groupEl);
        if (!block || !old) continue;
        const first = state.autoExpand
            ? state.blocks.find((b) => !b.groupEl.__fushiToc || __fushiTocHasDefault(b)) : null;
        const expand = first === block && __fushiTocHasDefault(block);
        const holder = el('div', {});
        __fushiTocRenderRows(holder, [__fushiTocDictRow(block, expand)], old.__fushiParentRow);
        const row = holder.children[0];
        for (const node of Array.from(holder.children)) old.parentNode.insertBefore(node, old);
        old.remove();
        if (state.focused === old) __fushiTocMenuFocus(state.menu, row);
        if (expand) { state.autoExpand = false; expandedRow = row; }
    }
    if (expandedRow) {
        __fushiTocPositionMenu(state.menu, state.anchor);
        if (state.focused === state.initialFocus) {
            const target = __fushiTocMenuItems(state.menu).find((r) => r.__fushiSpec && r.__fushiSpec.focus);
            __fushiTocMenuFocus(state.menu, target);
        }
    }
}

// 宿主顶栏按钮 / 词条头 ☰ / 弹窗动作 toc（默认 T、手柄 Select）：开关总目录。
window.fushiPopupToggleToc = function (anchor) {
    if (!__fushiIsTocFeatureEnabled()) return false;
    if (__fushiTocMenu && __fushiTocMenu.kind === 'all') { __fushiTocCloseMenu(); return true; }
    let a = anchor || null;
    if (!a) {
        const container = __fushiContainer();
        a = container && container.querySelector ? container.querySelector('.toc-button') : null;
        if (a && typeof a.getBoundingClientRect === 'function') {
            const r = a.getBoundingClientRect();
            if (!(r.width > 0)) a = null;
        }
    }
    return __fushiTocOpenAllMenu(a);
};

function buildTocButton() {
    const button = el('button', {
        className: 'inline-action-button ctx-adjust-button toc-button',
        onclick: (e) => {
            if (e) e.stopPropagation();
            window.fushiPopupToggleToc(button);
        },
    });
    button.setAttribute('aria-haspopup', 'menu');
    setButtonIcon(button, 'toc');
    if (__fushiPopupReducedMotion()) button.classList.add('no-motion');
    setInlineButtonTip(button, __fushiTocTipWithKey(__fushiTocText('ButtonTip', 'Contents ({key})', { key: '{key}' }), __fushiTocKeyHint('toc')));
    return button;
}

// ---------- 内容内搜索 ----------
var __fushiFind = null;
const FUSHI_FIND_HL = 'fushi-find';
const FUSHI_FIND_HL_CURRENT = 'fushi-find-current';

function __fushiFindHighlightsSupported() {
    return typeof CSS !== 'undefined' && !!CSS.highlights && typeof Highlight === 'function' &&
        typeof document.createRange === 'function';
}

// 一本词典的文字流：文本节点按序拼接（跳过注音、脚本、搜索自己插的占位行），带回指。
function __fushiFindFlow(block) {
    if (block.bodyEl.__fushiFindFlow && block.bodyEl.__fushiFindFlowGen === __fushiFind.flowGen) return block.bodyEl.__fushiFindFlow;
    const segs = [];
    let text = '';
    const walk = (node) => {
        for (const child of node.childNodes || []) {
            if (child.nodeType === 3) {
                const v = child.nodeValue != null ? child.nodeValue : (child.textContent || '');
                if (!v) continue;
                segs.push({ node: child, start: text.length, end: text.length + v.length });
                text += v;
            } else if (child.nodeType === 1 && !__fushiTocSkipped(child)) {
                walk(child);
            }
        }
    };
    walk(block.bodyEl);
    let lower = '';
    for (const ch of text) {
        const l = ch.toLowerCase();
        lower += l.length === ch.length ? l : ch;
    }
    const flow = { text, lower, segs };
    block.bodyEl.__fushiFindFlow = flow;
    block.bodyEl.__fushiFindFlowGen = __fushiFind.flowGen;
    return flow;
}

// [start, end) → 落在哪些文本节点的哪一段。
function __fushiFindPieces(flow, start, end) {
    const pieces = [];
    let lo = 0;
    let hi = flow.segs.length - 1;
    while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (flow.segs[mid].end <= start) lo = mid + 1; else hi = mid;
    }
    for (let i = lo; i < flow.segs.length && flow.segs[i].start < end; i++) {
        const s = flow.segs[i];
        const from = Math.max(start, s.start) - s.start;
        const to = Math.min(end, s.end) - s.start;
        if (to > from) pieces.push({ node: s.node, start: from, end: to });
    }
    return pieces;
}

// ---------- 变形匹配（搜 take 命中 took / taken，搜 する 命中 した）----------
// 词形还原不在 JS 里另写一份：正文按「词」（字母 / 数字连续段，CJK 连续段整段）切成单元、
// 去重后一批交给宿主（popupLemmas 桥：app 内 / 应用外覆盖窗走本机词典引擎，浏览器扩展经
// /api/lookup/lemmas 问 app 或服务端），回每个单元的词元（UTF-16 区间 + 全部候选原形，
// saw → {saw, see}）。查询词按同一规则切单元、同样交宿主还原成词元序列；命中判据：正文里
// 连续的词元（相邻两个之间只隔空白 / 连字符这类非词字符）逐位与查询词元的候选原形集合有
// 交集——单词查询（序列长 1）即「查询原形集合 ∩ 正文词元原形集合」，短语查询（take place）
// 命中 took place，高亮从首词起点到末词终点。结果按单元缓存到本次弹窗；分块渲染后到的
// 新块、新查询词只补问缺的那部分。宿主给不出（预览、旧 app、没装词典）就只做子串匹配。
const FUSHI_LEMMA_UNIT = /[\p{L}\p{M}\p{N}]+/gu;
const FUSHI_LEMMA_WORD_CHAR = /[\p{L}\p{M}\p{N}]/u;
const FUSHI_LEMMA_BATCH_TEXTS = 5000;
const FUSHI_LEMMA_BATCH_CHARS = 150000;
var __fushiLemma = null;

function __fushiLemmaState() {
    const generation = window._renderGeneration;
    if (!__fushiLemma || __fushiLemma.generation !== generation) {
        __fushiLemma = { generation, off: false, tokens: new Map(), pending: new Set() };
    }
    return __fushiLemma;
}

// 业务调用一律经能力闸门 __fushiPopupBridge：宿主没声明 popupLemmas（预览、旧宿主清单
// 里为 false）就视为没有变形匹配，只做子串匹配。
function __fushiLemmaBridgeAvailable() {
    const bridge = window.flutter_inappwebview;
    return fushiHasBridge('popupLemmas') && !!bridge && typeof bridge.callHandler === 'function';
}

function __fushiLemmaUnits(text) {
    const units = [];
    FUSHI_LEMMA_UNIT.lastIndex = 0;
    let m;
    while ((m = FUSHI_LEMMA_UNIT.exec(text)) !== null) units.push({ text: m[0], start: m.index });
    return units;
}

// 缺的单元一批（超上限再分几批）问宿主；回来后存进缓存并重跑当前搜索。
function __fushiLemmaRequest(texts) {
    const state = __fushiLemmaState();
    if (state.off || !__fushiLemmaBridgeAvailable()) { state.off = true; return; }
    const missing = [];
    for (const t of texts) {
        if (!state.tokens.has(t) && !state.pending.has(t)) { state.pending.add(t); missing.push(t); }
    }
    let batch = [];
    let chars = 0;
    const flush = () => {
        if (!batch.length) return;
        const sent = batch;
        batch = [];
        chars = 0;
        const done = (reply) => {
            if (__fushiLemma !== state) return;
            for (const t of sent) state.pending.delete(t);
            const tokens = reply && Array.isArray(reply.tokens) ? reply.tokens : null;
            if (!tokens || tokens.length !== sent.length) { state.off = true; return; }
            for (let i = 0; i < sent.length; i++) {
                const list = Array.isArray(tokens[i]) ? tokens[i] : [];
                // 第三项是候选原形数组；BUG-6363 之前的宿主每个词元只回一个原形字符串。
                state.tokens.set(sent[i], list.filter((t) => Array.isArray(t) && t.length === 3)
                    .map((t) => ({
                        start: t[0] | 0,
                        length: t[1] | 0,
                        lemmas: new Set((Array.isArray(t[2]) ? t[2] : [t[2]]).map((l) => String(l).toLowerCase())),
                    }))
                    .filter((t) => t.lemmas.size));
            }
            if (__fushiFind && __fushiFind.query) __fushiFindRun({ keepIndex: true });
        };
        try {
            Promise.resolve(__fushiPopupBridge.callHandler('popupLemmas', { texts: sent }))
                .then(done, () => done(null));
        } catch (_) {
            done(null);
        }
    };
    for (const t of missing) {
        if (batch.length >= FUSHI_LEMMA_BATCH_TEXTS || chars + t.length > FUSHI_LEMMA_BATCH_CHARS) flush();
        batch.push(t);
        chars += t.length;
    }
    flush();
}

// 查询词的词元序列（每项一个候选原形集合）：查询按单元切开，每个单元必须被宿主的词元
// 首尾相接完整覆盖，且查询首尾不带非词字符；否则（或宿主给不出）为 null，只做子串匹配。
// 有单元还没问到原形时返回 { missing: [单元…] }。
function __fushiLemmaQuerySeq(query) {
    const state = __fushiLemmaState();
    if (state.off) return null;
    const q = String(query || '').trim();
    if (!q) return null;
    const units = __fushiLemmaUnits(q);
    if (!units.length || units[0].start !== 0) return null;
    const last = units[units.length - 1];
    if (last.start + last.text.length !== q.length) return null;
    const missing = units.filter((u) => !state.tokens.has(u.text)).map((u) => u.text);
    if (missing.length) return { missing };
    const seq = [];
    for (const unit of units) {
        let at = 0;
        for (const t of state.tokens.get(unit.text)) {
            if (t.start !== at || t.length <= 0) return null;
            seq.push(t.lemmas);
            at += t.length;
        }
        if (at !== unit.text.length) return null;
    }
    return seq.length ? seq : null;
}

// 正文 [flow] 里与查询词元序列 [seq] 逐位相交的连续词元段 → 命中区间。没问到原形的单元
// 记进 [ask] 并断开序列（不跨它拼短语）。
function __fushiLemmaMatches(flow, seq, state, ask) {
    const found = [];
    let run = [];
    const scan = () => {
        for (let i = 0; i + seq.length <= run.length;) {
            let ok = true;
            for (let j = 0; ok && j < seq.length; j++) {
                const t = run[i + j];
                if (j > 0 && FUSHI_LEMMA_WORD_CHAR.test(flow.text.slice(run[i + j - 1].end, t.start))) ok = false;
                if (ok) {
                    let meet = false;
                    for (const l of t.lemmas) if (seq[j].has(l)) { meet = true; break; }
                    ok = meet;
                }
            }
            if (ok) {
                found.push({ start: run[i].start, end: run[i + seq.length - 1].end });
                i += seq.length;
            } else {
                i += 1;
            }
        }
        run = [];
    };
    for (const unit of __fushiLemmaUnits(flow.text)) {
        const tokens = state.tokens.get(unit.text);
        if (!tokens) { ask.push(unit.text); scan(); continue; }
        for (const t of tokens) {
            const start = unit.start + t.start;
            run.push({ start, end: start + t.length, lemmas: t.lemmas });
        }
    }
    scan();
    return found;
}

function __fushiFindCollect(blocks, query) {
    const q = String(query || '');
    const hits = [];
    let needle = '';
    for (const ch of q) {
        const l = ch.toLowerCase();
        needle += l.length === ch.length ? l : ch;
    }
    needle = needle.trim() ? needle : '';
    const state = needle ? __fushiLemmaState() : null;
    // { missing } = 查询词的原形还在路上（先出子串结果，回来再重跑）；null = 不做变形匹配。
    let seq = needle ? __fushiLemmaQuerySeq(q) : null;
    const ask = [];
    if (seq && !Array.isArray(seq)) { ask.push(...seq.missing); seq = null; }
    for (const block of blocks) {
        block.hitCount = 0;
        if (!needle) continue;
        const flow = __fushiFindFlow(block);
        let found = [];
        if (seq) {
            found = __fushiLemmaMatches(flow, seq, state, ask);
        } else if (state && !state.off && ask.length) {
            // 查询词的原形回来之前，顺手把正文单元一起问掉（同一批跨边界）。
            for (const unit of __fushiLemmaUnits(flow.text)) if (!state.tokens.has(unit.text)) ask.push(unit.text);
        }
        // 子串命中：与变形命中重叠的让位给变形命中（高亮落在真实词形 took / taking 整词上）。
        // 两边都按起点升序，游标一起往前走。
        const lemmaCount = found.length;
        let next = 0;
        let at = flow.lower.indexOf(needle);
        while (at >= 0) {
            const end = at + needle.length;
            while (next < lemmaCount && found[next].end <= at) next++;
            if (next >= lemmaCount || found[next].start >= end) found.push({ start: at, end });
            at = flow.lower.indexOf(needle, at + Math.max(1, needle.length));
        }
        found.sort((a, b) => a.start - b.start);
        for (const h of found) {
            hits.push({ block, start: h.start, end: h.end, pieces: __fushiFindPieces(flow, h.start, h.end) });
            block.hitCount++;
        }
    }
    if (ask.length && state && !state.off) __fushiLemmaRequest(Array.from(new Set(ask)));
    return hits;
}

function __fushiFindInScope(block) {
    const find = __fushiFind;
    if (!find || !block) return false;
    const scope = find.scope;
    if (scope.kind === 'entry') return block.entryIdx === scope.entryIdx;
    if (scope.kind === 'dict') return block.entryIdx === scope.entryIdx && block.dictName === scope.dictName;
    return true;
}

function __fushiFindScopedHits() {
    const find = __fushiFind;
    if (!find) return [];
    return find.hits.map((h, i) => i).filter((i) => __fushiFindInScope(find.hits[i].block));
}

// 画高亮用的区间。优先 StaticRange：活的 Range 每次改 DOM 都要逐个维护，命中上万处时
// 插一个徽章都要好几秒；命中区间在正文变动后本来就整批重算，用不着跟着动。
function __fushiFindRange(hit) {
    if (!hit.pieces.length) return null;
    const first = hit.pieces[0];
    const last = hit.pieces[hit.pieces.length - 1];
    if (typeof StaticRange === 'function') {
        return new StaticRange({
            startContainer: first.node, startOffset: first.start,
            endContainer: last.node, endOffset: last.end,
        });
    }
    return __fushiFindLiveRange(hit, null);
}

function __fushiFindLiveRange(hit, reuse) {
    if (!hit.pieces.length || typeof document.createRange !== 'function') return null;
    const range = reuse || document.createRange();
    const first = hit.pieces[0];
    const last = hit.pieces[hit.pieces.length - 1];
    range.setStart(first.node, first.start);
    range.setEnd(last.node, last.end);
    return range;
}

function __fushiFindHitRect(hit) {
    if (!hit) return null;
    if (hit.marks && hit.marks.length) {
        const r = hit.marks[0].getBoundingClientRect();
        return r && (r.width || r.height) ? r : null;
    }
    // 量几何只用一个活 Range 反复挪。
    const find = __fushiFind;
    const range = __fushiFindLiveRange(hit, find && find.measure);
    if (find) find.measure = range;
    if (!range || typeof range.getBoundingClientRect !== 'function') return null;
    const r = range.getBoundingClientRect();
    return r && (r.width || r.height) ? r : null;
}

// WebKit 不画 user-select:none 文字上的 ::highlight（BUG-2607）：任一片段落在
// user-select:none 之下就整体退回包 <mark>。[seen] 是本次绘制里按父元素记下的结论。
function __fushiFindNeedsMark(hit, seen) {
    if (!hit || !hit.pieces || !hit.pieces.length) return false;
    return hit.pieces.some((p) => {
        const parent = p && p.node && p.node.parentElement;
        if (!parent) return false;
        let none = seen.get(parent);
        if (none === undefined) {
            try {
                const cs = getComputedStyle(parent);
                none = !!cs && (cs.userSelect || cs.webkitUserSelect) === 'none';
            } catch (_) {
                none = false;
            }
            seen.set(parent, none);
        }
        return none;
    });
}

// 找命中所在的宿主元素：start === 0 包 <mark> 后原文本节点会被移进 <mark.fushi-find-mark>
// 里，直接读 node.parentElement 会拿到即将被摘掉的 <mark>；往上爬出包装层保证拆包后仍连通。
function __fushiFindAnchorElement(hit) {
    if (!hit || !hit.pieces || !hit.pieces.length) return null;
    let el = hit.pieces[0].node && hit.pieces[0].node.parentElement;
    while (el && el.classList && el.classList.contains('fushi-find-mark')) {
        el = el.parentElement;
    }
    return el || null;
}

function __fushiFindClearPaint() {
    const find = __fushiFind;
    if (__fushiFindHighlightsSupported()) {
        try { CSS.highlights.delete(FUSHI_FIND_HL); CSS.highlights.delete(FUSHI_FIND_HL_CURRENT); } catch (_) { /* no-op */ }
    }
    if (!find) return;
    let unwrapped = false;
    for (const hit of find.hits || []) {
        if (!hit.marks) continue;
        for (const mark of hit.marks) {
            const parent = mark.parentNode;
            if (!parent) continue;
            while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
            parent.removeChild(mark);
            if (typeof parent.normalize === 'function') parent.normalize();
            unwrapped = true;
        }
        hit.marks = null;
    }
    // 包过 <mark> 文本节点就被切开了：文字流作废，下次重算。
    if (unwrapped) find.flowGen++;
}

function __fushiFindPaint() {
    const find = __fushiFind;
    if (!find) return;
    const useHighlights = __fushiFindHighlightsSupported();
    const markedNodes = new Set();
    const selectNone = new Map();
    const needsMark = find.hits.map((hit) => {
        if (!hit.pieces.length) return false;
        const yes = !useHighlights || !!hit.marks || __fushiFindNeedsMark(hit, selectNone);
        if (yes) for (const p of hit.pieces) markedNodes.add(p.node);
        return yes;
    });
    // 同一文本节点只要有一处退回 <mark>，同节点上的其他命中也一并走 <mark>：
    // splitText 会切分该文本节点，不能让同节点上的 ::highlight Range 引用到失效偏移。
    if (useHighlights && markedNodes.size) {
        let changed = true;
        while (changed) {
            changed = false;
            find.hits.forEach((hit, i) => {
                if (needsMark[i] || !hit.pieces.length) return;
                if (hit.pieces.some((p) => markedNodes.has(p.node))) {
                    needsMark[i] = true;
                    for (const p of hit.pieces) markedNodes.add(p.node);
                    changed = true;
                }
            });
        }
    }
    const piecesByNode = new Map();
    const newlyMarked = [];
    find.hits.forEach((hit, i) => {
        if (!needsMark[i] || !hit.pieces.length || hit.marks) return;
        hit.marks = new Array(hit.pieces.length);
        newlyMarked.push(hit);
        hit.pieces.forEach((p, pieceIdx) => {
            let bucket = piecesByNode.get(p.node);
            if (!bucket) {
                bucket = [];
                piecesByNode.set(p.node, bucket);
            }
            bucket.push({
                start: p.start,
                end: p.end,
                onWrap: (mark) => { hit.marks[pieceIdx] = mark; },
            });
        });
    });
    if (piecesByNode.size) {
        __fushiWrapTextNodePieces(piecesByNode, () => {
            const mark = document.createElement('mark');
            mark.className = 'fushi-find-mark';
            return mark;
        });
        for (const hit of newlyMarked) hit.marks = hit.marks.filter(Boolean);
    }
    const all = [];
    let current = null;
    find.hits.forEach((hit, i) => {
        if (!hit.pieces.length) return;
        if (needsMark[i]) {
            for (const m of hit.marks || []) m.classList.toggle('is-current', i === find.index);
            return;
        }
        const range = __fushiFindRange(hit);
        if (!range) return;
        if (i === find.index) current = range;
        else all.push(range);
    });
    if (useHighlights) {
        try {
            CSS.highlights.set(FUSHI_FIND_HL, new Highlight(...all));
            if (current) {
                const h = new Highlight(current);
                h.priority = 1;
                CSS.highlights.set(FUSHI_FIND_HL_CURRENT, h);
            } else {
                CSS.highlights.delete(FUSHI_FIND_HL_CURRENT);
            }
        } catch (_) { /* 不支持就只剩计数与跳转 */ }
    }
}

// 「只看命中」：范围内每本词典里，没命中的块折成一行虚线提示（点开恢复）。只在全是块级
// 子元素的那一层折（混着文字的段落不拆）；命中所在的块往下一层继续折。字太少的一串（词性
// 标签、标题行）不折。
function __fushiFindFold(container, hitEls, depth, folds, style) {
    if (!container || depth > 8) return;
    const kids = [];
    for (const child of container.childNodes || []) {
        if (child.nodeType === 3) {
            if (/\S/.test(child.nodeValue || '')) return;
            continue;
        }
        if (child.nodeType !== 1 || __fushiTocHasClass(child, ['fushi-find-fold'])) continue;
        if (__fushiTocSkipped(child)) continue;
        const st = style(child);
        if (st.hidden) continue;
        if (!st.block) return;
        kids.push(child);
    }
    if (!kids.length) return;
    if (kids.length === 1) {
        if (hitEls.has(kids[0])) __fushiFindFold(kids[0], hitEls, depth + 1, folds, style);
        return;
    }
    let run = [];
    const flush = () => {
        const list = run;
        run = [];
        if (!list.length) return;
        const chars = list.reduce((n, k) => n + __fushiTocNorm(k.textContent).length, 0);
        if (chars < 60) return;
        const fold = el('div', { className: 'fushi-find-fold' });
        fold.setAttribute('role', 'button');
        fold.setAttribute('tabindex', '0');
        fold.textContent = __fushiTocText('FoldedCount', '{count} sections without matches', { count: list.length });
        const record = { placeholder: fold, els: list };
        const open = (e) => {
            if (e) { e.preventDefault(); e.stopPropagation(); }
            __fushiFindUnfold(record);
        };
        fold.addEventListener('click', open);
        fold.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') open(e); });
        container.insertBefore(fold, list[0]);
        for (const k of list) k.classList.add('fushi-find-folded');
        folds.push(record);
    };
    for (const k of kids) {
        if (hitEls.has(k)) {
            flush();
            __fushiFindFold(k, hitEls, depth + 1, folds, style);
        } else {
            run.push(k);
        }
    }
    flush();
}

function __fushiFindUnfold(record) {
    if (!record || record.open) return;
    record.open = true;
    for (const k of record.els) k.classList.remove('fushi-find-folded');
    if (record.placeholder.parentNode) record.placeholder.parentNode.removeChild(record.placeholder);
}

function __fushiFindUnfoldEl(node) {
    const find = __fushiFind;
    if (!find || !find.folds) return;
    const record = find.folds.find((f) => f.els.includes(node));
    if (record) __fushiFindUnfold(record);
}

function __fushiFindClearFolds() {
    const find = __fushiFind;
    if (!find || !find.folds) return;
    for (const record of find.folds) __fushiFindUnfold(record);
    find.folds = [];
}

function __fushiFindApplyFolds() {
    const find = __fushiFind;
    __fushiFindClearFolds();
    for (const block of find.blocks) {
        const inScope = __fushiFindInScope(block);
        block.groupEl.classList.toggle('fushi-find-out', !inScope);
    }
    if (find.mode !== 'hits') return;
    const hitsOf = new Map();
    for (const hit of find.hits) {
        const list = hitsOf.get(hit.block);
        if (list) list.push(hit); else hitsOf.set(hit.block, [hit]);
    }
    const style = __fushiTocStyleReader();
    for (const block of find.blocks) {
        if (!__fushiFindInScope(block)) continue;
        const hitEls = new Set();
        for (const hit of hitsOf.get(block) || []) {
            for (const p of hit.pieces) {
                // 祖先已经记过就不用再往上爬。
                for (let n = p.node.parentNode; n && n !== block.bodyEl && !hitEls.has(n); n = n.parentNode) hitEls.add(n);
            }
        }
        __fushiFindFold(block.bodyEl, hitEls, 0, find.folds, style);
    }
}

function __fushiFindDecorateCounts() {
    const find = __fushiFind;
    for (const block of find.blocks) {
        let badge = block.summaryEl.querySelector('.fushi-find-count');
        if (!badge) {
            badge = el('span', { className: 'fushi-find-count' });
            const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
            const name = block.summaryEl.querySelector('.dict-name');
            const before = crumb || (name ? name.nextSibling : null);
            if (before) block.summaryEl.insertBefore(badge, before);
            else block.summaryEl.appendChild(badge);
        }
        if (block.summaryEl.classList) block.summaryEl.classList.add('fushi-toc-labelled');
        const hits = __fushiTocText('HitCount', '{count} matches', { count: block.hitCount || 0 });
        const inScope = __fushiFindInScope(block);
        // 范围外：前缀「不在范围内 ·」单独一段，窄屏（触屏）由 CSS 收起只留命中数，变暗已经说明了。
        while (badge.firstChild) badge.removeChild(badge.firstChild);
        if (!inScope) badge.appendChild(el('span', { className: 'fushi-find-count-scope', textContent: __fushiTocText('OutOfScope', 'Not in scope') + ' · ' }));
        badge.appendChild(document.createTextNode(hits));
        badge.title = inScope ? hits : __fushiTocText('OutOfScope', 'Not in scope') + ' · ' + hits;
        badge.classList.toggle('is-zero', !block.hitCount);
    }
}

function __fushiFindRemoveCounts() {
    for (const block of __fushiTocBlocks()) {
        const badge = block.summaryEl.querySelector('.fushi-find-count');
        if (badge) badge.remove();
        block.groupEl.classList.remove('fushi-find-out');
    }
}

function __fushiFindScopeLabel(scope) {
    const find = __fushiFind;
    if (scope.kind === 'all') return __fushiTocText('ScopeAll', 'Whole popup');
    const block = find.blocks.find((b) => b.entryIdx === scope.entryIdx);
    const term = block ? block.term : '';
    if (scope.kind === 'entry') return __fushiTocText('ScopeEntry', 'All dictionaries of {term}', { term });
    return term + ' › ' + __fushiDictDisplayName(scope.dictName);
}

function __fushiFindScopeCount(scope) {
    const find = __fushiFind;
    let n = 0;
    for (const block of find.blocks) {
        if (scope.kind === 'entry' && block.entryIdx !== scope.entryIdx) continue;
        if (scope.kind === 'dict' && (block.entryIdx !== scope.entryIdx || block.dictName !== scope.dictName)) continue;
        n += block.hitCount || 0;
    }
    return n;
}

// 粘顶偏移只写在要粘的标题上。自定义属性会继承：写在词条容器上，开 / 关一次搜索就让
// 整页节点重算样式（实测约 1 秒）。
const FUSHI_STICKY_HEADERS = '.glossary-section > .category-body > .glossary-group > .dict-label';
function __fushiFindSyncStickyTop(find) {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    const top = find ? (find.bar.offsetHeight || 0) + 'px' : '';
    // 高度没变、词典块也没有新到的：不用再走一遍（每跳一处命中都会来）。
    if (find && find.stickyTop === top && find.stickyBlocks === find.blocks) return;
    if (find) { find.stickyTop = top; find.stickyBlocks = find.blocks; }
    for (const head of container.querySelectorAll(FUSHI_STICKY_HEADERS)) {
        if (!head.style) continue;
        if (top) head.style.setProperty('--fushi-sticky-top', top);
        else if (typeof head.style.removeProperty === 'function') head.style.removeProperty('--fushi-sticky-top');
    }
}

function __fushiFindUpdateBar() {
    const find = __fushiFind;
    if (!find || !find.bar) return;
    // 标题行的粘顶线让到搜索条下面。
    __fushiFindSyncStickyTop(find);
    const scoped = __fushiFindScopedHits();
    const pos = scoped.indexOf(find.index);
    find.countEl.textContent = find.query
        ? (scoped.length ? (pos + 1 > 0 ? pos + 1 : 0) + ' / ' + scoped.length : __fushiTocText('NoMatches', 'No matches'))
        : '';
    find.bar.classList.toggle('is-empty', !!find.query && !scoped.length);
    find.prevBtn.disabled = !scoped.length;
    find.nextBtn.disabled = !scoped.length;
    find.scopeBtn.querySelector('.fushi-find-scope-text').textContent = __fushiFindScopeLabel(find.scope);
    for (const b of find.modeBtns) b.setAttribute('aria-pressed', b.dataset.mode === find.mode ? 'true' : 'false');
}

function __fushiFindRun(opts) {
    const find = __fushiFind;
    if (!find) return;
    __fushiFindClearPaint();
    __fushiFindClearFolds();
    const prev = opts && opts.keepIndex && find.index >= 0 ? find.hits[find.index] : null;
    find.blocks = __fushiTocBlocks();
    find.hits = __fushiFindCollect(find.blocks, find.query);
    const scoped = __fushiFindScopedHits();
    find.index = scoped.length ? scoped[0] : -1;
    // 变形结果晚到的重跑：停在原来那处（或它所在位置之后的第一处），不把用户拽走。
    const kept = prev ? scoped.find((i) => find.hits[i].block === prev.block && find.hits[i].end > prev.start) : undefined;
    if (kept !== undefined) {
        find.index = kept;
    } else if (scoped.length && !(opts && opts.fromStart)) {
        // 从当前位置往下找第一处（视口里已经在看的那处优先），不总是跳回开头。
        const scroller = __fushiPopupScroller();
        const view = __fushiTocViewport(scroller);
        const line = view.top + (find.bar ? find.bar.offsetHeight || 0 : 0);
        // 收起的、整张都在线上方的词典一次跳过，不逐处量。
        const skip = new Map();
        for (const i of scoped) {
            const block = find.hits[i].block;
            let above = skip.get(block);
            if (above === undefined) {
                above = block.groupEl.open === false || __fushiClientRect(block.groupEl).bottom < line;
                skip.set(block, above);
            }
            if (above) continue;
            const r = __fushiFindHitRect(find.hits[i]);
            if (r && r.bottom >= line) { find.index = i; break; }
        }
    }
    __fushiFindApplyFolds();
    __fushiFindPaint();
    __fushiFindDecorateCounts();
    __fushiFindUpdateBar();
    if (find.index >= 0) __fushiFindReveal(find.hits[find.index]);
}

function __fushiFindReveal(hit) {
    if (!hit || !hit.pieces.length) return;
    const host = __fushiFindAnchorElement(hit);
    __fushiTocEnsureVisible(host);
    const go = () => {
        const rect = __fushiFindHitRect(hit);
        if (!rect) return;
        const scroller = __fushiPopupScroller();
        const view = __fushiTocViewport(scroller);
        const top = view.top + __fushiTocStickyOffset(hit.block) + 8;
        if (rect.top >= top && rect.bottom <= view.bottom - 8) return;
        const fake = { getBoundingClientRect: () => rect };
        __fushiTocScrollTo(fake, __fushiTocStickyOffset(hit.block), { align: 'center', anchorEl: host });
    };
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(go);
    else go();
}

function __fushiFindGo(index) {
    const find = __fushiFind;
    if (!find || index < 0 || index >= find.hits.length) return false;
    find.index = index;
    __fushiFindPaint();
    __fushiFindUpdateBar();
    __fushiFindReveal(find.hits[index]);
    return true;
}

function __fushiFindStep(step) {
    const find = __fushiFind;
    if (!find) return false;
    const scoped = __fushiFindScopedHits();
    if (!scoped.length) return false;
    let at = scoped.indexOf(find.index);
    at = at < 0 ? (step > 0 ? 0 : scoped.length - 1) : (at + step + scoped.length) % scoped.length;
    return __fushiFindGo(scoped[at]);
}

// 软键盘弹起（visualViewport 变矮）：把当前命中挪回看得见的地方。
function __fushiFindKeepCurrentVisible() {
    const find = __fushiFind;
    if (!find || find.index < 0) return;
    __fushiFindReveal(find.hits[find.index]);
}

function __fushiFindSetScope(scope) {
    const find = __fushiFind;
    if (!find) return;
    find.scope = scope;
    __fushiFindRun({ fromStart: true });
}

function __fushiFindOpenScopeMenu() {
    const find = __fushiFind;
    if (!find) return;
    const rows = [];
    const same = (a, b) => a.kind === b.kind && a.entryIdx === b.entryIdx && a.dictName === b.dictName;
    const push = (scope, level) => rows.push({
        kind: 'item', level, label: __fushiFindScopeLabel(scope),
        meta: String(__fushiFindScopeCount(scope)),
        current: same(scope, find.scope), focus: same(scope, find.scope),
        onActivate: () => { __fushiTocCloseMenu(); __fushiFindSetScope(scope); },
    });
    push({ kind: 'all' }, 1);
    const focusEntry = find.scope.kind === 'all' ? (find.blocks[0] ? find.blocks[0].entryIdx : 0) : find.scope.entryIdx;
    const seen = new Set();
    for (const block of find.blocks) {
        if (!seen.has(block.entryIdx)) {
            seen.add(block.entryIdx);
            push({ kind: 'entry', entryIdx: block.entryIdx }, 1);
        }
        if (block.entryIdx === focusEntry) push({ kind: 'dict', entryIdx: block.entryIdx, dictName: block.dictName }, 2);
    }
    __fushiTocOpenMenu(find.scopeBtn, { kind: 'scope', title: __fushiTocText('ScopeTitle', 'Search scope'), rows });
}

function __fushiFindBuildBar() {
    const bar = el('div', { className: 'fushi-find-bar' });
    bar.setAttribute('role', 'search');
    __fushiTocSkinOf(bar);
    const scopeBtn = el('button', { className: 'fushi-find-scope', type: 'button' });
    scopeBtn.setAttribute('aria-haspopup', 'menu');
    scopeBtn.appendChild(el('span', { className: 'fushi-find-scope-text' }));
    scopeBtn.appendChild(el('span', { className: 'fushi-toc-crumb-caret', 'aria-hidden': 'true' }));
    scopeBtn.addEventListener('click', (e) => { e.stopPropagation(); __fushiFindOpenScopeMenu(); });
    const field = el('label', { className: 'fushi-find-field' });
    field.appendChild(el('span', { className: 'fushi-find-glass', innerHTML: iconSvg('search') }));
    const input = el('input', { className: 'fushi-find-input', type: 'search' });
    input.setAttribute('placeholder', __fushiTocText('FindPlaceholder', 'Search in definitions'));
    input.setAttribute('enterkeyhint', 'search');
    input.setAttribute('autocomplete', 'off');
    input.setAttribute('spellcheck', 'false');
    field.appendChild(input);
    const countEl = el('span', { className: 'fushi-find-counter' });
    countEl.setAttribute('aria-live', 'polite');
    field.appendChild(countEl);
    const mkBtn = (cls, icon, tip, fn) => {
        const b = el('button', { className: 'fushi-find-btn ' + cls, type: 'button' });
        b.innerHTML = iconSvg(icon);
        b.setAttribute('aria-label', tip);
        b.title = tip;
        b.addEventListener('mousedown', (e) => e.preventDefault());
        b.addEventListener('click', (e) => { e.stopPropagation(); fn(); });
        return b;
    };
    const prevBtn = mkBtn('is-prev', 'chevronUp', __fushiTocText('FindPrev', 'Previous match'), () => __fushiFindStep(-1));
    const nextBtn = mkBtn('is-next', 'chevronDown', __fushiTocText('FindNext', 'Next match'), () => __fushiFindStep(1));
    const seg = el('div', { className: 'fushi-find-seg' });
    seg.setAttribute('role', 'group');
    const modeBtns = [['all', __fushiTocText('ModeAll', 'All')], ['hits', __fushiTocText('ModeHits', 'Matches only')]]
        .map(([mode, label]) => {
            const b = el('button', { className: 'fushi-find-mode', type: 'button', textContent: label });
            b.dataset.mode = mode;
            b.addEventListener('mousedown', (e) => e.preventDefault());
            b.addEventListener('click', (e) => {
                e.stopPropagation();
                if (!__fushiFind || __fushiFind.mode === mode) return;
                __fushiFind.mode = mode;
                __fushiFindApplyFolds();
                __fushiFindUpdateBar();
                if (__fushiFind.index >= 0) __fushiFindReveal(__fushiFind.hits[__fushiFind.index]);
            });
            seg.appendChild(b);
            return b;
        });
    const closeBtn = mkBtn('is-close', 'close', __fushiTocText('FindClose', 'Close search'), () => __fushiFindClose({ keepPosition: true }));
    bar.appendChild(scopeBtn);
    bar.appendChild(field);
    bar.appendChild(prevBtn);
    bar.appendChild(nextBtn);
    bar.appendChild(seg);
    bar.appendChild(closeBtn);
    let timer = 0;
    input.addEventListener('input', () => {
        clearTimeout(timer);
        timer = setTimeout(() => {
            if (!__fushiFind) return;
            __fushiFind.query = input.value;
            __fushiFindRun();
        }, 140);
    });
    input.addEventListener('keydown', (e) => {
        if (e.isComposing) return;
        if (e.key === 'Enter') {
            e.preventDefault();
            e.stopPropagation();
            if (__fushiFind && __fushiFind.query !== input.value) {
                clearTimeout(timer);
                __fushiFind.query = input.value;
                __fushiFindRun();
                return;
            }
            __fushiFindStep(e.shiftKey ? -1 : 1);
        } else if (e.key === 'Escape' || e.key === 'Esc') {
            e.preventDefault();
            e.stopPropagation();
            __fushiFindClose({ keepPosition: true });
        }
    });
    bar.addEventListener('click', (e) => e.stopPropagation());
    return { bar, input, countEl, prevBtn, nextBtn, scopeBtn, modeBtns };
}

function __fushiFindMount(bar) {
    const container = __fushiContainer();
    const scroller = __fushiPopupScroller();
    if (!container) return;
    if (__fushiIsDocScroller(scroller) || scroller === container) {
        if (scroller === container) container.insertBefore(bar, container.firstChild);
        else container.parentNode.insertBefore(bar, container);
    } else {
        // 容器的某个祖先在滚：条放在滚动容器里、容器前面，才能粘在它顶上。
        let child = container;
        while (child.parentNode && child.parentNode !== scroller) child = child.parentNode;
        scroller.insertBefore(bar, child);
    }
}

// scope：{kind:'all'} | {kind:'entry', entryIdx} | {kind:'dict', entryIdx, dictName}
function __fushiFindOpen(scope) {
    const container = __fushiContainer();
    if (!container || !container.querySelector('.entry')) return false;
    __fushiTocCloseMenu();
    const wanted = scope || { kind: 'all' };
    if (__fushiFind) {
        __fushiFind.scope = wanted;
        try { __fushiFind.input.focus(); __fushiFind.input.select(); } catch (_) { /* no-op */ }
        __fushiFindRun({ fromStart: true });
        return true;
    }
    const parts = __fushiFindBuildBar();
    const touch = document.documentElement.classList.contains('fushi-touch');
    __fushiFind = Object.assign(parts, {
        scope: wanted,
        mode: touch ? 'hits' : 'all',
        query: '',
        hits: [],
        index: -1,
        blocks: __fushiTocBlocks(),
        folds: [],
        flowGen: 1,
    });
    __fushiFindMount(parts.bar);
    document.documentElement.classList.add('fushi-find-open');
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    __fushiFindUpdateBar();
    __fushiScheduleContentResizeReport();
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => parts.bar.classList.add('visible'));
    else parts.bar.classList.add('visible');
    try { parts.input.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    return true;
}

function __fushiFindClose(opts) {
    const find = __fushiFind;
    if (!find) return;
    const anchorHit = opts && opts.keepPosition && find.index >= 0 ? find.hits[find.index] : null;
    const anchorEl = __fushiFindAnchorElement(anchorHit);
    __fushiFindClearPaint();
    __fushiFindClearFolds();
    __fushiFindRemoveCounts();
    __fushiFind = null;
    try { find.input.blur(); } catch (_) { /* no-op */ }
    if (find.bar.parentNode) find.bar.parentNode.removeChild(find.bar);
    document.documentElement.classList.remove('fushi-find-open');
    __fushiFindSyncStickyTop(null);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    __fushiScheduleContentResizeReport();
    if (anchorEl && anchorEl.isConnected) {
        const block = find.blocks.find((b) => b === anchorHit.block);
        __fushiTocScrollTo(anchorEl, block ? __fushiTocStickyOffset(block) : 0, { align: 'center', instant: true });
    }
}

window.fushiPopupOpenFind = function () {
    if (!__fushiIsTocFeatureEnabled()) return false;
    return __fushiFindOpen({ kind: 'all' });
};

// 弹窗动作执行体（fushiPopupRunAction）的前置挂钩：目录菜单开着时上 / 下一个词条的键
// （手柄十字键）改为在菜单里移动；搜索条开着且有命中时跳上 / 下一处命中。没接返回 undefined。
window.__fushiTocRouteAction = function (action) {
    if (action !== 'next' && action !== 'prev') return undefined;
    const step = action === 'next' ? 1 : -1;
    if (__fushiTocMenu) return __fushiTocMenuMove(step);
    if (__fushiFind && __fushiFind.hits.length) return __fushiFindStep(step);
    return undefined;
};

// 目录 / 内容内搜索的键（默认 T / Ctrl+F）是弹窗 scope 的两个动作（toc / find），与制卡等
// 同一个键盘监听（__fushiPopupKeyListener）、同一张注入表：app 内注入 null 由 Dart 派发
// （同一次按键不会让 JS 与 Flutter 各开关一次目录），app 外查词窗吃注入的绑定，扩展吃内置
// 默认。扩展里监听挂在宿主页 document 上，只认来自弹窗内部的按键。
function __fushiTocEventInPopup(e) {
    const root = window.__fushiRoot;
    if (!root) return true;
    const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
    return path.includes(root) || (root.host && path.includes(root.host));
}

window.__fushiTocAcceptsKey = function (e) {
    return !__fushiTocMenu && __fushiTocEventInPopup(e);
};

// ===== 底部跳转按钮排（反馈 MDu3nqGVHc，方案 A）=====
// 上 / 下一个词典 | 上 / 下一个词条 | 到顶 / 到底，开关是设置「显示跳转按钮」
// （window.popupNavButtons，扩展经 theme 的 --fushi-popup-nav）。app 内弹窗、查词页、app 外
// 查词窗与浏览器扩展共用这一份；四个新动作（dictprev / dictnext / top / bottom）也是快捷键的
// 执行体，不依赖按钮排开着。
//   · 文档自己滚的宿主：按钮排 position:fixed 贴可见底边（app 内 WebView 比外壳高，见
//     __fushiVisibleViewportHeight），容器后面垫一块等高的占位，正文不会被它盖住；
//   · 元素在滚的宿主（扩展）：按钮排是词条容器的最后一个孩子，position:sticky 贴底，自己就占位。
const NAV_GLYPHS = {
    dictprev: 'chevronUp',
    dictnext: 'chevronDown',
    prev: 'navEntryPrev',
    next: 'navEntryNext',
    top: 'navTop',
    bottom: 'navBottom',
};
// 视口矮于这个数（视觉 px）且内容放不下时，整排收成右下角一颗按钮。
const NAV_COMPACT_HEIGHT = 320;
var __fushiNavBar = null;
var __fushiNavSpacer = null;
var __fushiNavExpanded = false;
// 跳转后的显式落点 {entry, block}：末尾的词条 / 词典滚不到顶边，按滚动位置反推会一直停在
// 前一个，连点就走不动。用户自己滚动 / 点别处后作废，改按滚动位置推。
var __fushiNavCursor = null;
var __fushiNavFollowBottom = false;
var __fushiNavRaf = 0;
var __fushiNavObserver = null;
var __fushiNavObserved = null;

function __fushiNavLabel(action) {
    switch (action) {
        case 'dictprev': return __fushiTocText('NavPrevDictionary', 'Previous dictionary');
        case 'dictnext': return __fushiTocText('NavNextDictionary', 'Next dictionary');
        case 'prev': return __fushiTocText('NavPrevEntry', 'Previous entry');
        case 'next': return __fushiTocText('NavNextEntry', 'Next entry');
        case 'top': return __fushiTocText('NavTop', 'To top');
        case 'bottom': return __fushiTocText('NavBottom', 'To bottom');
        default: return __fushiTocText('NavMore', 'More jump buttons');
    }
}

function __fushiNavEntries() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return [];
    return Array.from(container.querySelectorAll(':scope > .entry'));
}

function __fushiNavBlocksOf(entry) {
    return entry ? Array.from(entry.querySelectorAll(
        '.glossary-section > .category-body > .glossary-group')) : [];
}

// 滚动几何，单位是滚动容器自己的滚动单位。
function __fushiNavMetrics(scroller) {
    const max = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    return { top: scroller.scrollTop, max };
}

// 不算按钮排，正文放不放得下。app 内外壳会长到 innerHeight 为止，所以文档宿主拿 innerHeight 比。
function __fushiNavOverflows(scroller) {
    if (__fushiIsDocScroller(scroller)) {
        const spacer = __fushiNavSpacer && __fushiNavSpacer.isConnected ? __fushiNavSpacer.offsetHeight || 0 : 0;
        return (__fushiScrollHeight() - spacer) * __fushiPopupContentZoom()
            > (window.innerHeight || 0) - (window.__fushiBottomCoverPx || 0) + 8;
    }
    const bar = __fushiNavBar && __fushiNavBar.isConnected ? __fushiNavBar.offsetHeight || 0 : 0;
    return scroller.scrollHeight - bar > scroller.clientHeight + 8;
}

function __fushiNavWanted(scroller) {
    if (window.popupNavButtons !== true || __fushiArticleState()) return false;
    const rendered = __fushiNavEntries().length;
    if (!rendered) return false;
    // 尾批词条还在建时按查询结果的条数判，免得首帧没有、建完又冒出来。
    const total = window._renderInProgress && Array.isArray(window.lookupEntries)
        ? Math.max(rendered, window.lookupEntries.length) : rendered;
    return total > 1 || __fushiNavOverflows(scroller);
}

// ---------- 当前位置 ----------
// 可见区顶边压着的词条 / 词典。词条在一列里纵坐标单调，二分；多列时同一词条的词典并排，
// 取文档序里第一个还没滚过去的。
function __fushiNavPosition() {
    const entries = __fushiNavEntries();
    if (!entries.length) return { entries, entry: -1, blocks: [], block: -1, reached: false };
    if (__fushiNavCursor && __fushiNavCursor.entry < entries.length) {
        const blocks = __fushiNavBlocksOf(entries[__fushiNavCursor.entry]);
        return {
            entries, entry: __fushiNavCursor.entry, blocks,
            block: Math.min(__fushiNavCursor.block, blocks.length - 1), reached: true,
        };
    }
    const line = __fushiStickyLine() + 12;
    let lo = 0;
    let hi = entries.length - 1;
    let entry = 0;
    while (lo <= hi) {
        const mid = (lo + hi) >> 1;
        if (__fushiClientRect(entries[mid]).top <= line) { entry = mid; lo = mid + 1; } else hi = mid - 1;
    }
    const blocks = __fushiNavBlocksOf(entries[entry]);
    let block = blocks.length - 1;
    let reached = true;
    for (let i = 0; i < blocks.length; i++) {
        const rect = __fushiClientRect(blocks[i]);
        if (rect.bottom <= line) continue;
        block = i;
        // 标题还在下半屏：算没读到这一本，「下一个词典」先停在它这里。
        reached = rect.top - line < __fushiVisibleViewportHeight() / 2;
        break;
    }
    return { entries, entry, blocks, block, reached };
}

// 下一步落到哪本词典：{entry, block}，到头返回 null。没有词典块的词条（只有释义列表）跳过。
function __fushiNavDictTarget(step) {
    const at = __fushiNavPosition();
    if (at.entry < 0) return null;
    const inEntry = at.block + (step > 0 && !at.reached ? 0 : step);
    if (inEntry >= 0 && inEntry < at.blocks.length) return { entry: at.entry, block: inEntry };
    for (let i = at.entry + step; i >= 0 && i < at.entries.length; i += step) {
        const count = __fushiNavBlocksOf(at.entries[i]).length;
        if (count) return { entry: i, block: step > 0 ? 0 : count - 1 };
    }
    return null;
}

function __fushiNavAtTop(scroller) {
    return __fushiNavMetrics(scroller).top <= 1;
}

// 每个方向还走不走得动（到头的按钮变淡、不可点）。上一个词典 / 词条在第一个上时，只要没在
// 最顶，仍可回到结果开头。
function __fushiNavAvailability(scroller) {
    const at = __fushiNavPosition();
    const m = __fushiNavMetrics(scroller);
    const scrolled = m.top > 1;
    return {
        dictprev: scrolled || !!__fushiNavDictTarget(-1),
        dictnext: !!__fushiNavDictTarget(1),
        prev: scrolled || at.entry > 0,
        next: at.entry >= 0 && at.entry < at.entries.length - 1,
        top: scrolled,
        bottom: m.top < m.max - 1,
    };
}

// ---------- 动作 ----------
function __fushiNavScrollTo(scroller, top, instant) {
    __fushiBeginReadingJump();
    const host = __fushiIsDocScroller(scroller) ? window : scroller;
    try {
        host.scrollTo({ top, behavior: instant || __fushiPopupReducedMotion() ? 'instant' : 'smooth' });
    } catch (_) {
        scroller.scrollTop = top;
    }
}

function __fushiNavGoDictionary(step) {
    const target = __fushiNavDictTarget(step);
    if (!target) {
        // 已在第一本：没停在最顶就回到结果开头。
        return step < 0 && __fushiNavGoTop();
    }
    const entry = __fushiNavEntries()[target.entry];
    const block = __fushiNavBlocksOf(entry)[target.block];
    if (!block) return false;
    __fushiNavFollowBottom = false;
    __fushiNavCursor = target;
    // 蓝三角跟着走，制卡 / 发音快捷键才落在看着的词条上。
    if (typeof window.__fushiMarkDictionaryEntry === 'function') window.__fushiMarkDictionaryEntry(target.entry);
    // 只把按需渲染的占位转回真实高度；折起的词典保持折起（与目录跳转不同）。
    if (entry.classList.contains('fushi-lazy-entry')) __fushiUnlazyEntry(entry);
    const go = () => {
        if (!block.isConnected) return;
        const find = __fushiFind && __fushiFind.bar;
        __fushiTocScrollTo(block, find ? find.offsetHeight || 0 : 0);
        __fushiTocFlash(block);
    };
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => requestAnimationFrame(go));
    else go();
    __fushiNavScheduleState();
    return true;
}

// 上 / 下一个词条。按钮从看着的词条起步；与快捷键共用同一个落点（fushiFocusDictionaryEntry）。
function __fushiNavGoEntry(step) {
    const at = __fushiNavPosition();
    if (at.entry < 0) return false;
    const target = at.entry + step;
    if (target >= at.entries.length) return false;
    if (target < 0) return __fushiNavGoTop();
    return window.fushiFocusDictionaryEntry(target) === 'moved';
}

function __fushiNavGoTop() {
    const scroller = __fushiPopupScroller();
    if (!__fushiNavEntries().length || __fushiNavAtTop(scroller)) return false;
    __fushiNavFollowBottom = false;
    __fushiNavCursor = { entry: 0, block: 0 };
    __fushiNavScrollTo(scroller, 0, false);
    __fushiNavScheduleState();
    return true;
}

// 到底 = 到「全部结果」的底：尾批词条、按需渲染的占位、触底才加载的后续结果都还可能把底边往下
// 推，所以先贴住底边，每次内容变高再跟过去，直到用户自己滚动 / 点别处 / 按别的跳转。
function __fushiNavGoBottom() {
    const entries = __fushiNavEntries();
    if (!entries.length) return false;
    const scroller = __fushiPopupScroller();
    const m = __fushiNavMetrics(scroller);
    if (m.top >= m.max - 1 && !window._renderInProgress) return false;
    const lazy = entries.filter((e) => e.classList.contains('fushi-lazy-entry'));
    for (const e of lazy) __fushiUnlazyEntry(e);
    __fushiNavFollowBottom = true;
    __fushiNavStickBottom(lazy.length > 0 || !!window._renderInProgress);
    __fushiNavScheduleState();
    return true;
}

function __fushiNavStickBottom(instant) {
    if (!__fushiNavFollowBottom) return;
    const scroller = __fushiPopupScroller();
    const entries = __fushiNavEntries();
    if (!entries.length) return;
    const last = entries.length - 1;
    __fushiNavCursor = { entry: last, block: Math.max(0, __fushiNavBlocksOf(entries[last]).length - 1) };
    const m = __fushiNavMetrics(scroller);
    if (m.top < m.max - 1) __fushiNavScrollTo(scroller, m.max, instant);
}

// 弹窗动作执行体（fushiPopupRunAction）按 id 分派到这里；到头返回 false，这一下交还给页面。
window.fushiPopupJump = function (action) {
    if (__fushiArticleState()) return false;
    __fushiNavWatch();
    switch (action) {
        case 'dictprev': return __fushiNavGoDictionary(-1);
        case 'dictnext': return __fushiNavGoDictionary(1);
        case 'prev': return __fushiNavGoEntry(-1);
        case 'next': return __fushiNavGoEntry(1);
        case 'top': return __fushiNavGoTop();
        case 'bottom': return __fushiNavGoBottom();
        default: return false;
    }
};

// ---------- 按钮排 ----------
function __fushiNavButton(action) {
    const button = el('button', { className: 'fushi-nav-btn', type: 'button' });
    button.dataset.nav = action;
    setButtonIcon(button, NAV_GLYPHS[action] || (action === 'more' ? 'navMore' : 'navExpand'));
    // 不抢走正文 / 宿主的焦点与选区；点击不冒泡到「点空白处关弹窗」。
    button.addEventListener('mousedown', (e) => e.preventDefault());
    button.addEventListener('click', (e) => {
        e.preventDefault();
        e.stopPropagation();
        if (button.getAttribute('aria-disabled') === 'true') return;
        if (action === 'more') __fushiNavOpenMore(button);
        else if (action === 'expand') { __fushiNavExpanded = true; __fushiNavUpdate(); }
        else window.fushiPopupJump(action);
    });
    return button;
}

function __fushiNavOpenMore(anchor) {
    const can = __fushiNavAvailability(__fushiPopupScroller());
    __fushiTocOpenMenu(anchor, {
        kind: 'nav',
        ariaLabel: __fushiNavLabel('more'),
        rows: ['top', 'bottom'].map((action) => ({
            kind: 'item',
            label: __fushiNavLabel(action),
            icon: NAV_GLYPHS[action],
            dim: !can[action],
            onActivate: () => { __fushiTocCloseMenu(); window.fushiPopupJump(action); },
        })),
    });
}

function __fushiNavBuild() {
    const bar = el('div', { className: 'fushi-nav' });
    bar.setAttribute('role', 'toolbar');
    const pill = el('div', { className: 'fushi-nav-pill' });
    bar.appendChild(pill);
    const add = (action) => pill.appendChild(__fushiNavButton(action));
    const sep = () => pill.appendChild(el('span', { className: 'fushi-nav-sep', 'aria-hidden': 'true' }));
    add('dictprev');
    add('dictnext');
    sep();
    add('prev');
    add('next');
    sep();
    add('top');
    add('bottom');
    add('more');
    add('expand');
    bar.addEventListener('click', (e) => e.stopPropagation());
    return bar;
}

// 尺寸按视觉 px 定：弹窗整体缩小（zoom < 1）时反向放大，触屏命中区始终 ≥48。
function __fushiNavLayout(bar, scroller) {
    const zoom = __fushiPopupContentZoom();
    const unit = zoom < 1 ? 1 / zoom : 1;
    const html = document.documentElement;
    const touch = html.classList.contains('fushi-touch') || isCoarsePointerType();
    const button = (touch ? 48 : 36) * unit;
    const doc = __fushiIsDocScroller(scroller);
    const viewHeight = (doc ? __fushiVisibleViewportHeight() : scroller.clientHeight * zoom);
    const width = doc ? (window.innerWidth || 0) / zoom : scroller.clientWidth;
    const compact = viewHeight < NAV_COMPACT_HEIGHT && __fushiNavOverflows(scroller);
    if (!compact) __fushiNavExpanded = false;
    const folded = compact && !__fushiNavExpanded;
    // 六颗 + 两条分隔（各 9）+ 内边距 8；放不下就把到顶 / 到底收进「⋯」。
    const narrow = !folded && width < button * 6 + 26 * unit;
    bar.className = 'fushi-nav' + (doc ? '' : ' is-sticky') + (folded ? ' is-folded' : '')
        + (narrow ? ' is-narrow' : '');
    __fushiTocSkinOf(bar);
    bar.classList.toggle('is-touch', touch);
    bar.style.setProperty('--fushi-nav-btn', button + 'px');
    bar.style.setProperty('--fushi-nav-row', (touch ? 56 : 42) * unit + 'px');
    if (doc) {
        const hidden = Math.max(0, (window.innerHeight || 0) - __fushiVisibleViewportHeight());
        bar.style.setProperty('--fushi-nav-bottom', hidden / zoom + 'px');
    }
}

function __fushiNavMount(bar, scroller) {
    const container = __fushiContainer();
    if (__fushiIsDocScroller(scroller)) {
        if (bar.parentNode !== container.parentNode) container.parentNode.appendChild(bar);
    } else if (container.lastChild !== bar) {
        // 增量渲染会把新词条接在它后面：每次都搬回末尾。
        container.appendChild(bar);
    }
}

// 文档宿主：容器后面垫出按钮排与宿主悬浮控件占的高度，正文末尾才滚得到它们上边。
function __fushiNavSyncSpacer(scroller, row) {
    const container = __fushiContainer();
    const cover = (window.__fushiBottomCoverPx || 0) / __fushiPopupContentZoom();
    const height = row + (__fushiNavEntries().length ? cover : 0);
    if (!(height > 0) || !container.parentNode || !__fushiIsDocScroller(scroller)) {
        if (__fushiNavSpacer && __fushiNavSpacer.parentNode) __fushiNavSpacer.parentNode.removeChild(__fushiNavSpacer);
        return;
    }
    if (!__fushiNavSpacer) __fushiNavSpacer = el('div', { className: 'fushi-nav-spacer', 'aria-hidden': 'true' });
    __fushiNavSpacer.style.height = height + 'px';
    if (container.nextSibling !== __fushiNavSpacer) {
        container.parentNode.insertBefore(__fushiNavSpacer, container.nextSibling);
    }
}

function __fushiNavUnmount() {
    if (__fushiNavBar && __fushiNavBar.parentNode) __fushiNavBar.parentNode.removeChild(__fushiNavBar);
    if (__fushiTocMenu && __fushiTocMenu.kind === 'nav') __fushiTocCloseMenu();
}

// 该有就挂上、不该有就摘掉，并重算尺寸与可点状态。幂等：渲染、增量追加、改宽、内容变高都调它。
function __fushiNavUpdate() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    if (window.popupNavButtons !== true) {
        __fushiNavUnmount();
        if (__fushiNavSpacer || window.__fushiBottomCoverPx) __fushiNavSyncSpacer(__fushiPopupScroller(), 0);
        if (__fushiNavFollowBottom) __fushiNavStickBottom(true);
        return;
    }
    const scroller = __fushiPopupScroller();
    if (!scroller || !__fushiNavWanted(scroller)) {
        __fushiNavUnmount();
        if (scroller) __fushiNavSyncSpacer(scroller, 0);
    } else {
        if (!__fushiNavBar) __fushiNavBar = __fushiNavBuild();
        const bar = __fushiNavBar;
        bar.setAttribute('aria-label', __fushiTocText('NavButtons', 'Jump buttons'));
        bar.querySelectorAll('.fushi-nav-btn').forEach((b) =>
            setInlineButtonTip(b, b.dataset.nav === 'expand'
                ? __fushiTocText('NavButtons', 'Jump buttons') : __fushiNavLabel(b.dataset.nav)));
        __fushiNavLayout(bar, scroller);
        __fushiNavMount(bar, scroller);
        __fushiNavSyncSpacer(scroller, parseFloat(bar.style.getPropertyValue('--fushi-nav-row')));
        __fushiNavRefreshState();
    }
    __fushiNavObserve(container);
    __fushiNavStickBottom(true);
}
window.__fushiNavUpdate = __fushiNavUpdate;

window.__fushiNavRefreshIcons = function () {
    if (!__fushiNavBar) return;
    __fushiNavBar.querySelectorAll('[data-icon]').forEach((button) => {
        button.innerHTML = iconSvg(button.dataset.icon);
    });
    __fushiNavUpdate();
};

function __fushiNavRefreshState() {
    const bar = __fushiNavBar;
    if (!bar || !bar.isConnected) return;
    const can = __fushiNavAvailability(__fushiPopupScroller());
    bar.querySelectorAll('.fushi-nav-btn').forEach((button) => {
        const state = can[button.dataset.nav];
        // aria-disabled 而不是 disabled：键盘焦点停在按钮上时不会因为到头而丢失。
        if (state === undefined) return;
        const value = state ? 'false' : 'true';
        if (button.getAttribute('aria-disabled') !== value) button.setAttribute('aria-disabled', value);
    });
}

function __fushiNavScheduleState() {
    if (__fushiNavRaf || typeof requestAnimationFrame !== 'function') return;
    __fushiNavRaf = requestAnimationFrame(() => {
        __fushiNavRaf = 0;
        __fushiNavRefreshState();
    });
}

var __fushiNavUpdateRaf = 0;
function __fushiNavScheduleUpdate() {
    if (__fushiNavUpdateRaf || typeof requestAnimationFrame !== 'function') return;
    __fushiNavUpdateRaf = requestAnimationFrame(() => {
        __fushiNavUpdateRaf = 0;
        __fushiNavUpdate();
    });
}

// 新一轮查词：落点、贴底、展开态都属于上一轮。
function __fushiNavReset() {
    __fushiNavCursor = null;
    __fushiNavFollowBottom = false;
    __fushiNavExpanded = false;
    __fushiNavUnmount();
}

// 用户自己动了滚动位置：落点作废、不再贴底。点按钮排（或它的菜单）里面不算。
function __fushiNavReleaseCursor(e) {
    if (!__fushiNavCursor && !__fushiNavFollowBottom && !__fushiNavExpanded) return;
    const path = e && typeof e.composedPath === 'function' ? e.composedPath() : [];
    if (__fushiNavBar && path.includes(__fushiNavBar)) {
        if (!e || e.type === 'pointerdown' || e.type === 'keydown') return;
    }
    if (__fushiTocMenu && __fushiTocMenu.kind === 'nav' && path.includes(__fushiTocMenu.menu)) return;
    __fushiNavCursor = null;
    __fushiNavFollowBottom = false;
    if (__fushiNavExpanded) {
        __fushiNavExpanded = false;
        __fushiNavScheduleUpdate();
    }
    __fushiNavScheduleState();
}

const NAV_SCROLL_KEYS = ['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End', ' '];

// 正文高度变了（展开词典、图片载入、尾批词条转回真实高度）就重算。
function __fushiNavObserve(container) {
    __fushiNavWatch();
    if (typeof ResizeObserver !== 'function' || __fushiNavObserved === container) return;
    if (__fushiNavObserver) __fushiNavObserver.disconnect();
    __fushiNavObserver = new ResizeObserver(__fushiNavScheduleUpdate);
    __fushiNavObserver.observe(container);
    __fushiNavObserved = container;
}

function __fushiNavWatch() {
    if (window.__fushiNavWatched || typeof window.addEventListener !== 'function') return;
    window.__fushiNavWatched = true;
    const opts = { capture: true, passive: true };
    window.addEventListener('scroll', __fushiNavScheduleState, opts);
    window.addEventListener('resize', () => { if (window.popupNavButtons === true) __fushiNavScheduleUpdate(); });
    for (const type of ['wheel', 'touchmove', 'pointerdown']) window.addEventListener(type, __fushiNavReleaseCursor, opts);
    window.addEventListener('keydown', (e) => {
        if (NAV_SCROLL_KEYS.includes(e.key)) __fushiNavReleaseCursor(e);
    }, opts);
}

// 词条焦点的唯一落点（fushiFocusDictionaryEntry / …Move 的 applyCurrent）每次移动都报到这里：
// 用快捷键切词条之后，按钮从同一个词条接着走。
window.__fushiNavNoteEntry = function (index) {
    __fushiNavWatch();
    __fushiNavFollowBottom = false;
    __fushiNavCursor = { entry: index, block: 0 };
    __fushiNavScheduleState();
};

// 测试钩子（node 单测经 window.__test 取不到闭包里的 let，这里挂只读入口）。
window.__fushiTocDebug = {
    blocks: () => __fushiTocBlocks(),
    tocOf: (b) => __fushiTocOf(b),
    find: () => __fushiFind,
    menu: () => __fushiTocMenu,
};
