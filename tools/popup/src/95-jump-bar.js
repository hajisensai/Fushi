// ===== 跳转条（反馈 MDu3nqGVHc；2027-01-01 从弹窗里的小把手搬到弹窗外侧）=====
// 上 / 下一本词典、上 / 下一个词条、到顶 / 到底，以及直接选词典。app 内弹窗、查词页、app 外查词窗与
// 浏览器扩展共用这一份的状态与动作；四个动作（dictprev / dictnext / top / bottom）也是快捷键的执行体，
// 不依赖跳转条开着。设置（window.popupNav*，扩展经 theme 的 --fushi-popup-nav*）：
//   · popupNavButtons：要不要；popupNavTabs：竖条（默认）还是词典书签；
//   · popupNavSize：大小，百分比，默认 100；触屏点按区不小于默认，放不下时缩回放得下的大小；
//   · popupNavLeft：先放左边；popupNavPosition：上下位置，0（最上）～ 100（最下），按住拖着改，松手经
//     popupSettings 桥存回去；
//   · popupNavHiddenGroups：不要的组（dictionary / entry / end）。只管按钮，快捷键照常。
const NAV_GLYPHS = {
    dictprev: 'chevronUp',
    dictnext: 'chevronDown',
    prev: 'chevronUp',
    next: 'chevronDown',
    top: 'navTop',
    bottom: 'navBottom',
};
const NAV_GROUPS = [['dictionary', ['dictprev', 'dictnext']], ['entry', ['prev', 'next']], ['end', ['top', 'bottom']]];
// 按住移动超过这么多视觉 px 才算拖，之内算点。
const NAV_DRAG_SLOP = 6;
const NAV_POSITION_SETTING = 'lookup.popup_nav_position';
var __fushiNavDragging = false;
var __fushiNavBar = null;
var __fushiNavSpacer = null;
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

function __fushiNavGroups() {
    const hidden = Array.isArray(window.popupNavHiddenGroups) ? window.popupNavHiddenGroups : [];
    return NAV_GROUPS.filter(([name]) => !hidden.includes(name));
}

// 上下位置，0 ～ 1；宿主没给按居中。
function __fushiNavRatio() {
    const value = Number(window.popupNavPosition);
    return Number.isFinite(value) && window.popupNavPosition !== undefined && window.popupNavPosition !== null
        ? Math.min(1, Math.max(0, value / 100)) : 0.5;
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

// 正文放不放得下。app 内外壳会长到 innerHeight 为止，所以文档宿主拿 innerHeight 比。
function __fushiNavOverflows(scroller) {
    // 跳转条自己那一行不算正文：算进去会「因为有它才放不下」，来回闪。
    const row = __fushiNavRowHeight();
    if (__fushiIsDocScroller(scroller)) {
        const spacer = __fushiNavSpacer && __fushiNavSpacer.isConnected ? __fushiNavSpacer.offsetHeight || 0 : 0;
        return (__fushiScrollHeight() - spacer - row) * __fushiPopupContentZoom()
            > (window.innerHeight || 0) - (window.__fushiBottomCoverPx || 0) + 8;
    }
    return scroller.scrollHeight - row > scroller.clientHeight + 8;
}

function __fushiNavWanted(scroller) {
    if (window.popupNavButtons !== true || __fushiSettingsIsOpen() || __fushiArticleState() || !__fushiNavGroups().length) return false;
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
    return __fushiNavGoTo(target);
}

function __fushiNavGoTo(target) {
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
        __fushiTocScrollTo(block, __fushiTopBarsHeight());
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

// ---------- 跳转条：画什么 ----------
// 按钮不盖正文：画在弹窗卡片外面。三种画法共用一份状态（__fushiNavState）：
//   · app 内弹窗：网页画不出 WebView，由 Flutter 画（popupNavState 报状态，宿主调 fushiPopupJump /
//     fushiPopupJumpToDictionary 跳）；
//   · 应用外查词窗、浏览器扩展：宿主给出卡片与可用区域（fushiNavOutside.sync），这里把跳转条画在
//     宿主文档里、卡片旁边；
//   · 外面没地方、或整页查词没有「外面」：画在网页里，在正文上方单独占一行，正文往下让。
// 样式两种：竖条（默认）与词典书签（popupNavTabs）。
const NAV_SIZE_MIN = 70;
const NAV_SIZE_MAX = 200;
const RAIL_GAP = 8;
const RAIL_EDGE = 4;
const RAIL_PAD = 4;
// 词典、词条各是一块胶囊，两块之间的空。
const RAIL_SEP = 8;
const RAIL_SIZES = {
    mouse: { bar: 44, button: 36, min: 24, label: 40, tab: 30, tabs: 72, entry: 78 },
    touch: { bar: 48, button: 48, min: 32, label: 40, tab: 44, tabs: 76, entry: 104 },
};
const RAIL_HOLD_MS = 420;
const RAIL_REPEAT_MS = 170;
const RAIL_WHEEL_MS = 250;
// 词典多过这个数，列表里给一个筛选框。
const RAIL_FILTER_FROM = 9;
var __fushiNavPlacement = 'inline';
var __fushiNavCtx = null; // 宿主最近一次 sync 给的 { parent, card, area, avoid, hidden, onChange }
var __fushiNavSizeKey = '';
var __fushiNavSent = '';
var __fushiNavOuter = null; // 外侧跳转条
var __fushiNavInner = null; // 网页里的跳转条

function __fushiNavBlockName(block) {
    const body = block && block.querySelector('[data-dictionary]');
    const name = body ? body.getAttribute('data-dictionary') || '' : '';
    return name ? String(__fushiDictDisplayName(name) || name) : '';
}

// 跳转条要画的全部内容。字段与 app 的 popupNavState 契约一致。
function __fushiNavState(scroller) {
    const none = { visible: false, dictIndex: -1, dictTotal: 0, entryIndex: 0, entryTotal: 0,
        can: {}, dicts: [], prevDict: null, nextDict: null };
    if (!scroller || !__fushiNavWanted(scroller)) return none;
    const at = __fushiNavPosition();
    const line = __fushiStickyLine();
    const bottom = __fushiNavViewBottom(scroller);
    const named = (target) => target
        ? __fushiNavBlockName(__fushiNavBlocksOf(at.entries[target.entry])[target.block]) || null : null;
    return {
        visible: true,
        dictIndex: at.block,
        dictTotal: at.blocks.length,
        entryIndex: Math.max(0, at.entry),
        entryTotal: at.entries.length,
        can: __fushiNavAvailability(scroller),
        dicts: at.blocks.map((block) => {
            const rect = __fushiClientRect(block);
            return { name: __fushiNavBlockName(block), onScreen: rect.bottom > line + 1 && rect.top < bottom - 1 };
        }),
        prevDict: named(__fushiNavDictTarget(-1)),
        nextDict: named(__fushiNavDictTarget(1)),
    };
}

function __fushiNavViewBottom(scroller) {
    if (__fushiIsDocScroller(scroller)) return __fushiVisibleViewportHeight();
    return __fushiClientRect(scroller).bottom;
}

// 直接跳到当前词条的第 [index] 本。
window.fushiPopupJumpToDictionary = function (index) {
    if (__fushiArticleState()) return false;
    __fushiNavWatch();
    const at = __fushiNavPosition();
    if (at.entry < 0 || !(index >= 0) || index >= at.blocks.length) return false;
    return __fushiNavGoTo({ entry: at.entry, block: Math.floor(index) });
};

// 词条列表的内容：{term, reading, dicts, gloss}，按屏上的词条顺序。释义取第一条有字的。
const NAV_GLOSS_MAX = 60;
window.fushiPopupJumpEntries = function () {
    return __fushiNavEntries().map((node) => {
        const entry = (window.lookupEntries || [])[Number(node.dataset.fushiEntryIdx)];
        if (!entry) return { term: '', reading: '', dicts: 0, gloss: '' };
        const glossaries = (entry.glossaries || []).filter((g) => !isRedirectGlossary(g));
        let gloss = '';
        for (const g of glossaries) {
            gloss = glossaryPlainText(g);
            if (gloss) break;
        }
        return {
            term: entry.expression || '',
            reading: entry.reading && entry.reading !== entry.expression ? entry.reading : '',
            dicts: new Set(glossaries.map((g) => g.dictionary)).size,
            gloss: gloss.length > NAV_GLOSS_MAX ? gloss.slice(0, NAV_GLOSS_MAX) + '…' : gloss,
        };
    });
};

// 直接跳到第 [index] 个词条（屏上顺序）。
window.fushiPopupJumpToEntry = function (index) {
    if (__fushiArticleState()) return false;
    __fushiNavWatch();
    if (!(index >= 0) || index >= __fushiNavEntries().length) return false;
    return window.fushiFocusDictionaryEntry(Math.floor(index)) === 'moved';
};

// ---------- 跳转条：多大、放哪 ----------
// 大小倍率（popupNavSize，百分比）；宿主没给（旧 app 配新扩展）按默认。触屏的点按区不跟着缩。
function __fushiNavScale(touch) {
    const value = Number(window.popupNavSize);
    const scale = Number.isFinite(value) && value > 0
        ? Math.min(NAV_SIZE_MAX, Math.max(NAV_SIZE_MIN, value)) / 100 : 1;
    return touch ? Math.max(1, scale) : scale;
}

// 按 [scale] 排；调大到哪面都放不下就逐档缩回 100%，再放不下才是 null。
function __fushiRailFit(touch, place) {
    for (let scale = __fushiNavScale(touch); ; scale = Math.max(1, scale - 0.1)) {
        const placed = place(scale);
        if (placed || scale <= 1) return placed;
    }
}

function __fushiNavTouch() {
    return document.documentElement.classList.contains('fushi-touch') || isCoarsePointerType();
}

// 这一刻有哪几段。
function __fushiRailParts(state) {
    const groups = __fushiNavGroups().map(([name]) => name);
    return {
        dictionary: groups.includes('dictionary') && state.dictTotal > 0,
        entry: groups.includes('entry') && state.entryTotal > 1,
        end: groups.includes('end'),
    };
}

// 一种样式在一个方向上、最长 [max] 时的尺寸；放不下返回 null。
function __fushiRailPlan(style, vertical, max, parts, count, touch, scale) {
    // 尺寸表都是 100% 时的：先按它排，画的时候整条缩放。
    const plan = __fushiRailPlanBase(style, vertical, max / scale, parts, count, touch);
    return plan && Object.assign(plan, { width: plan.width * scale, height: plan.height * scale, scale });
}

function __fushiRailPlanBase(style, vertical, max, parts, count, touch) {
    const size = touch ? RAIL_SIZES.touch : RAIL_SIZES.mouse;
    if (style === 'tabs' && parts.dictionary) {
        const entry = parts.entry ? (vertical ? size.entry : 116) + 4 : 0;
        const end = parts.end ? (vertical ? size.tab : 40) : 0;
        const wanted = entry + end + count * ((vertical ? size.tab : size.tabs) + 4);
        const least = entry + end + 2 * ((vertical ? size.tab : size.tabs) + 4);
        if (max < Math.min(wanted, least)) return null;
        const length = Math.min(wanted, max);
        return { style, vertical, width: vertical ? size.tabs : length, height: vertical ? length : size.tab + 6, button: size.tab, labels: true };
    }
    const segments = [parts.dictionary, parts.entry].filter(Boolean).length;
    // 两段都没有（都关了）时只剩到顶 / 到底两颗。
    const buttons = segments ? segments * 2 : parts.end ? 2 : 0;
    if (!buttons) return null;
    const label = vertical ? size.label : 68;
    const fixed = RAIL_PAD * 2 * Math.max(1, segments) + Math.max(0, segments - 1) * RAIL_SEP;
    for (const labels of [true, false]) {
        const extra = fixed + (labels ? segments * label : 0);
        const button = Math.min(size.button, Math.floor((max - extra) / buttons));
        if (button < size.min || (labels && button < Math.min(28, size.button))) continue;
        const length = extra + buttons * button;
        return { style: 'bar', vertical, width: vertical ? size.bar : length, height: vertical ? length : size.bar, button, labels };
    }
    return null;
}

function __fushiRailHits(a, b) {
    return !!b && a.left < b.left + b.width && a.left + a.width > b.left &&
        a.top < b.top + b.height && a.top + a.height > b.top;
}

// 卡片外侧的落点：先用户选的那一侧，再另一侧，再上沿外、下沿外；不出 [area]、不盖 [avoid]（被查
// 的词）。四面都没地方返回 null。全部同一坐标系。
function __fushiRailPlace({ card, area, avoid, left, ratio, plan }) {
    const right = area.left + area.width - RAIL_EDGE;
    const bottom = area.top + area.height - RAIL_EDGE;
    const clampY = (y, h) => Math.max(area.top + RAIL_EDGE, Math.min(bottom - h, y));
    for (const onLeft of left ? [true, false] : [false, true]) {
        const size = plan(true, Math.min(area.height - RAIL_EDGE * 2, Math.max(card.height, 300)));
        if (!size) continue;
        const x = onLeft ? card.left - RAIL_GAP - size.width : card.left + card.width + RAIL_GAP;
        if (x < area.left + RAIL_EDGE || x + size.width > right) continue;
        const slack = card.height - size.height;
        const y = clampY(card.top + (slack > 0 ? slack * ratio : slack / 2), size.height);
        const tries = [y];
        if (avoid) tries.push(avoid.top + avoid.height + 2, avoid.top - size.height - 2);
        for (const top of tries) {
            const box = { left: x, top, width: size.width, height: size.height };
            if (top !== clampY(top, size.height) || __fushiRailHits(box, avoid)) continue;
            return Object.assign(box, { side: onLeft ? 'left' : 'right', slack: Math.max(0, slack), plan: size });
        }
    }
    const size = plan(false, Math.min(card.width, area.width - RAIL_EDGE * 2));
    if (!size) return null;
    for (const side of ['top', 'bottom']) {
        const top = side === 'top' ? card.top - RAIL_GAP - size.height : card.top + card.height + RAIL_GAP;
        if (top < area.top + RAIL_EDGE || top + size.height > bottom) continue;
        const ends = [card.left, card.left + card.width - size.width];
        for (const x of left ? ends : ends.reverse()) {
            const box = { left: Math.max(area.left + RAIL_EDGE, Math.min(right - size.width, x)), top,
                width: size.width, height: size.height };
            if (!__fushiRailHits(box, avoid)) return Object.assign(box, { side, slack: 0, plan: size });
        }
    }
    return null;
}

// 四面都放不下：弹窗在背着被查的词的那一头让出一条，跳转条放进去。弹窗会被压得太矮时返回 null。
const RAIL_CARD_MIN = 160;
function __fushiRailYield(ctx) {
    const { card, area, avoid, plan } = ctx;
    const size = plan(false, Math.min(card.width, area.width - RAIL_EDGE * 2));
    if (!size) return null;
    const need = RAIL_EDGE + size.height + RAIL_GAP;
    const wordAbove = !!avoid && avoid.top + avoid.height / 2 < card.top + card.height / 2;
    for (const side of wordAbove ? ['bottom', 'top'] : ['top', 'bottom']) {
        const top = side === 'top' ? Math.max(card.top, area.top + need) : card.top;
        const bottom = side === 'top' ? card.top + card.height
            : Math.min(card.top + card.height, area.top + area.height - need);
        if (bottom - top < RAIL_CARD_MIN) continue;
        const less = Object.assign({}, card, { top, height: bottom - top });
        const box = __fushiRailPlace(Object.assign({}, ctx, { card: less }));
        if (box) return { card: less, box };
    }
    return null;
}

// ---------- 跳转条：画 ----------
// 自带 shadow root 与样式：它可能落在宿主网页或查词窗的外层文档里，那边没有 popup.css。颜色从弹窗根
// 上读算好的值（__fushiRailColors）。Fushi = 实色胶囊，Apple = 玻璃，墨水屏 = 黑白实线、无动画。
const RAIL_CSS = `
:host{all:initial;display:block;box-sizing:border-box;font-family:inherit;direction:ltr;-webkit-user-select:none;user-select:none;touch-action:manipulation;cursor:default}
*{box-sizing:border-box}
button{all:unset;box-sizing:border-box;display:flex;align-items:center;justify-content:center;flex:none;cursor:pointer;position:relative;color:inherit;-webkit-tap-highlight-color:transparent}
button>svg{width:22px;height:22px;fill:currentColor;pointer-events:none;transition:transform .18s cubic-bezier(.2,0,0,1)}
button:active>svg{transform:scale(.82)}
button[aria-disabled="true"]{opacity:.34;cursor:default}
button[aria-disabled="true"]>svg{transform:none}
.rail{position:relative;width:100%;height:100%;display:flex;align-items:center;color:var(--r-fg);font-size:11px;line-height:1.3;animation:in .26s cubic-bezier(.2,0,0,1)}
.v{flex-direction:column}
@keyframes in{from{opacity:0;transform:scale(.92)}}
.bar{justify-content:center;gap:8px}
.seg{flex:none;display:flex;align-items:center;background:var(--r-bg);border-radius:16px;box-shadow:var(--r-shadow);overflow:hidden}
.v>.seg{flex-direction:column;width:100%;padding:4px 0}.h>.seg{height:100%;padding:0 4px}
.bar.v .btn{width:100%;height:var(--r-btn)}.bar.h .btn{height:100%;width:var(--r-btn)}
.btn::before,.label::before{content:"";position:absolute;inset:2px 4px;border-radius:12px;transition:background-color .15s ease}
.label::before{background:color-mix(in srgb,currentColor 9%,transparent)}
.label.open{color:var(--r-on-accent)}
.label.open::before,.label.open:hover::before{background:var(--r-accent)!important}
button:not([aria-disabled="true"]):hover::before{background:color-mix(in srgb,currentColor 12%,transparent)}
button:focus-visible::before{box-shadow:inset 0 0 0 2px currentColor}
.label{flex-direction:column;text-align:center;font-variant-numeric:tabular-nums;white-space:nowrap}
.bar.v .label{width:100%;height:var(--r-label)}.bar.h .label{width:68px;height:100%}
.label span{position:relative;max-width:100%;overflow:hidden;text-overflow:ellipsis}
.label span+span{font-size:13px;font-weight:600}
.label.pending{color:var(--r-accent)}
.tabs{gap:4px;color:var(--r-low-fg)}
.tabs.v{align-items:stretch}
.entry{flex:none;display:flex;align-items:center;justify-content:center;background:var(--r-bg);color:var(--r-fg);box-shadow:var(--r-shadow);overflow:hidden}
.v>.entry{flex-direction:column;width:60px;height:var(--r-entry);border-radius:4px 14px 14px 4px}
.h>.entry{width:116px;height:var(--r-tab);border-radius:14px 14px 4px 4px;align-self:flex-end}
.v>.entry .btn{width:100%;flex:1}.h>.entry .btn{height:100%;width:28px}
.v>.entry .label{width:100%;height:30px}.h>.entry .label{flex:1;height:100%}
.list{flex:1 1 auto;min-width:0;min-height:0;display:flex;gap:4px;overflow:auto;scrollbar-width:none;overscroll-behavior:contain}
.list::-webkit-scrollbar{display:none}
.v>.list{flex-direction:column;align-items:flex-start}.h>.list{align-items:flex-end}
.tab{display:block;text-align:center;padding:0 8px;font-size:12px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;background:linear-gradient(var(--r-low),var(--r-low)),var(--r-back);color:var(--r-low-fg);line-height:var(--r-tab);height:var(--r-tab);transition:width .2s cubic-bezier(.2,0,0,1),background-color .15s ease}
.v .tab{width:64px;border-radius:4px 10px 10px 4px}.h .tab{width:72px;border-radius:10px 10px 4px 4px}
.left .tab{align-self:flex-end;border-radius:10px 4px 4px 10px}.left>.entry{align-self:flex-end;border-radius:14px 4px 4px 14px}
.below .tab{border-radius:4px 4px 10px 10px}.below>.list,.below>.entry{align-items:flex-start;align-self:flex-start}
.backed.tabs{background:linear-gradient(var(--r-low),var(--r-low)),var(--r-back);border-radius:var(--r-radius);overflow:hidden}
.tab.seen{background:var(--r-bg);color:var(--r-fg)}
.tab.now{background:var(--r-accent);color:var(--r-on-accent)}
.v .tab.now{width:72px}
.tab:focus-visible{outline:2px solid var(--r-accent);outline-offset:-2px}
.end{background:linear-gradient(var(--r-low),var(--r-low)),var(--r-back);border-radius:10px;height:var(--r-tab);width:40px}
.left>.end{align-self:flex-end}
.tip{position:absolute;z-index:1;pointer-events:none;white-space:nowrap;max-width:260px;overflow:hidden;text-overflow:ellipsis;padding:4px 10px;border-radius:8px;font-size:12px;background:var(--r-tip);color:var(--r-tip-fg);opacity:0;transition:opacity .12s ease}
.tip.on{opacity:1}
.apple .tab.seen{background:color-mix(in srgb,var(--r-accent) 16%,var(--r-back))}
.apple .tab.now{background:var(--r-accent)}
.apple .seg{border-radius:22px;background:color-mix(in srgb,var(--r-bg) 72%,transparent);-webkit-backdrop-filter:blur(24px) saturate(1.8);backdrop-filter:blur(24px) saturate(1.8)}
.solid .seg{background:var(--r-bg);-webkit-backdrop-filter:none;backdrop-filter:none}
.eink,.eink *,.still,.still *{animation:none!important;transition:none!important}
.eink button:active>svg,.still button:active>svg{transform:none}
.eink .seg,.eink .entry,.eink .tab,.eink .end{border:1px solid var(--r-fg);box-shadow:none}
.eink .seg{border-radius:8px}
.eink .label::before{background:transparent;box-shadow:inset 0 0 0 1px var(--r-fg)}
.eink .tab.seen{border-width:2px}
.eink button:not([aria-disabled="true"]):active{background:var(--r-fg);color:var(--r-bg)}
`;

function __fushiRailSkin() {
    const probe = el('div', {});
    __fushiTocSkinOf(probe);
    const has = (name) => probe.classList.contains(name);
    return { eink: has('is-eink'), apple: has('is-apple'), still: has('no-motion'),
        solid: document.documentElement.classList.contains('fushi-solid-backdrop') };
}

function __fushiRailColors(skin) {
    const container = __fushiContainer();
    const style = getComputedStyle(container || document.documentElement);
    const pick = (fallback, ...names) => {
        for (const name of names) {
            const value = style.getPropertyValue(name).trim();
            if (value) return value;
        }
        return fallback;
    };
    const text = pick('#222', '--text-color');
    const back = pick('#fff', '--background-color');
    if (skin.eink) {
        return { bg: back, fg: text, low: back, 'low-fg': text, accent: text, 'on-accent': back, tip: text, 'tip-fg': back, shadow: 'none' };
    }
    const accent = pick('#4a66ac', '--fa-accent', '--md-sys-color-primary', '--md-primary');
    const shadow = '0 1px 3px rgba(0,0,0,.3),0 4px 12px rgba(0,0,0,.18)';
    const surface = pick(back, '--md-sys-color-surface-container-high', '--md-surface-container-high');
    if (skin.apple) {
        return { bg: back, fg: accent, low: surface, 'low-fg': text, accent, 'on-accent': pick('#fff', '--md-on-primary'), tip: text, 'tip-fg': back, shadow };
    }
    return {
        bg: surface, fg: text, low: surface, 'low-fg': text, accent,
        'on-accent': pick('#fff', '--md-sys-color-on-primary', '--md-on-primary'),
        tip: text, 'tip-fg': back, shadow,
    };
}

function __fushiRailCount(dict, current, total) {
    return dict ? __fushiTocText('NavDictionaryCount', 'Dict. {current}/{total}', { current, total })
        : __fushiTocText('NavEntryCount', 'Entry {current}/{total}', { current, total });
}

// 一根跳转条。[doc] 是它落在的文档。
function __fushiRailCreate(doc) {
    const host = doc.createElement('div');
    host.className = 'fushi-nav-rail';
    host.setAttribute('role', 'toolbar');
    const root = host.attachShadow({ mode: 'open' });
    const css = doc.createElement('style');
    css.textContent = RAIL_CSS;
    const body = doc.createElement('div');
    const tip = doc.createElement('div');
    tip.className = 'tip';
    root.append(css, body, tip);
    const rail = { host, root, body, tip, key: '', box: null, state: null, pending: -1, timer: 0, parts: {} };
    // 不抢正文 / 网页的焦点与选区，也不让宿主把这一下当成「点弹窗外面」。
    host.addEventListener('mousedown', (e) => e.preventDefault());
    for (const type of ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click', 'dblclick', 'touchstart', 'touchend', 'contextmenu']) {
        host.addEventListener(type, (e) => e.stopPropagation());
    }
    host.addEventListener('pointerdown', (e) => __fushiRailDragStart(rail, e));
    return rail;
}

function __fushiRailButton(rail, cls, action, icon, run) {
    const doc = rail.host.ownerDocument;
    const button = doc.createElement('button');
    button.className = cls;
    button.type = 'button';
    button.dataset.nav = action;
    if (icon) button.innerHTML = iconSvg(icon);
    let repeat = 0;
    let repeated = false;
    const stop = () => { clearTimeout(repeat); repeat = 0; };
    if (action === 'dictprev' || action === 'dictnext') {
        // 按住连着走。
        button.addEventListener('pointerdown', (e) => {
            if (e.button > 0) return;
            repeated = false;
            stop();
            rail.stopHold = stop; // 拖起来就不再连走
            const step = () => {
                repeated = true;
                if (run()) repeat = setTimeout(step, RAIL_REPEAT_MS);
            };
            repeat = setTimeout(step, RAIL_HOLD_MS);
        });
        for (const type of ['pointerup', 'pointerleave', 'pointercancel']) button.addEventListener(type, stop);
    }
    button.addEventListener('click', (e) => {
        e.preventDefault();
        if (rail.dragged || repeated || button.getAttribute('aria-disabled') === 'true') { repeated = false; return; }
        run();
    });
    button.addEventListener('pointerenter', (e) => { if (e.pointerType !== 'touch') __fushiRailTip(rail, button); });
    button.addEventListener('focus', () => { if (button.matches(':focus-visible')) __fushiRailTip(rail, button); });
    for (const type of ['pointerleave', 'pointerdown', 'blur']) button.addEventListener(type, () => __fushiRailTip(rail, null));
    return button;
}

function __fushiRailLabelNode(rail, kind) {
    const button = __fushiRailButton(rail, 'label', kind, null,
        () => __fushiRailListMenu(rail, button, kind));
    button.setAttribute('aria-haspopup', 'menu');
    const doc = rail.host.ownerDocument;
    button.append(doc.createElement('span'), doc.createElement('span'));
    if (kind === 'dictionaries') {
        // 滚轮只预选，停下来才跳：中间不一路乱滚。
        button.addEventListener('wheel', (e) => {
            const total = rail.state ? rail.state.dictTotal : 0;
            if (!total || !e.deltaY) return;
            e.preventDefault();
            e.stopPropagation();
            const from = rail.pending >= 0 ? rail.pending : Math.max(0, rail.state.dictIndex);
            rail.pending = Math.max(0, Math.min(total - 1, from + (e.deltaY > 0 ? 1 : -1)));
            __fushiRailPaint(rail);
            __fushiRailTip(rail, button);
            clearTimeout(rail.timer);
            rail.timer = setTimeout(() => {
                const index = rail.pending;
                rail.pending = -1;
                window.fushiPopupJumpToDictionary(index);
                __fushiRailPaint(rail);
            }, RAIL_WHEEL_MS);
        }, { passive: false });
    }
    return button;
}

function __fushiRailTipText(rail, action) {
    const state = rail.state;
    if (action === 'dictionaries') {
        const index = rail.pending >= 0 ? rail.pending : state.dictIndex;
        return state.dicts[index] ? state.dicts[index].name : __fushiTocText('NavChooseDictionary', 'Choose dictionary');
    }
    if (action === 'entries') return __fushiTocText('NavChooseEntry', 'Choose entry');
    if (action === 'dictprev' && state.prevDict) {
        return __fushiTocText('NavPrevDictionaryNamed', 'Previous: {name}', { name: state.prevDict });
    }
    if (action === 'dictnext' && state.nextDict) {
        return __fushiTocText('NavNextDictionaryNamed', 'Next: {name}', { name: state.nextDict });
    }
    if (/^dict:/.test(action)) return state.dicts[Number(action.slice(5))].name;
    return __fushiNavLabel(action === 'ends' ? 'more' : action);
}

// 提示画在卡片那一侧。查词窗只有卡片和跳转条两块区域看得见，提示得画进卡片里（rail.tipIn）。
function __fushiRailTip(rail, button) {
    if (!button || !rail.state) {
        rail.tip.classList.remove('on');
        return;
    }
    const text = __fushiRailTipText(rail, button.dataset.nav);
    const inside = rail.host.ownerDocument !== document;
    const parent = inside ? document.body : rail.root;
    if (rail.tip.ownerDocument !== document && inside) {
        rail.tip = el('div', { className: 'fushi-nav-tip' });
    }
    if (rail.tip.parentNode !== parent) parent.appendChild(rail.tip);
    rail.tip.textContent = text;
    const at = __fushiClientRect(button);
    const own = __fushiClientRect(rail.host);
    const s = rail.tip.style;
    s.left = s.right = s.top = s.bottom = 'auto';
    const side = rail.box ? rail.box.side : 'right';
    if (inside) {
        const zoom = __fushiPopupContentZoom();
        const card = __fushiNavCtx ? __fushiNavCtx.card : { left: 0, top: 0 };
        const box = rail.box || { left: 0, top: 0 };
        const x = box.left - card.left + (at.left - own.left);
        const y = box.top - card.top + (at.top - own.top) + at.height / 2 - 13;
        if (side === 'left') s.left = '8px'; else if (side === 'right') s.right = '8px'; else s.left = Math.max(8, x) / zoom + 'px';
        s.top = (side === 'top' ? 8 : Math.max(8, Math.min(window.innerHeight - 34, y))) / zoom + 'px';
    } else {
        const scale = own.width / (rail.host.offsetWidth || own.width) || 1;
        if (side === 'left') s.left = 'calc(100% + 6px)';
        else if (side === 'right') s.right = 'calc(100% + 6px)';
        else s.left = (at.left - own.left) / scale + 'px';
        if (side === 'top') s.top = 'calc(100% + 6px)';
        else if (side === 'bottom') s.bottom = 'calc(100% + 6px)';
        else s.top = ((at.top + at.height / 2 - own.top) / scale - 13) + 'px';
    }
    rail.tip.classList.add('on');
}

// 菜单开在弹窗里、挨着跳转条。跳转条在卡片外时锚在卡片靠它的那条边上；[tall]（词典 / 词条列表）从卡片顶上
// 开始，整张卡片的高都用得上。
function __fushiRailAnchor(rail, button, tall) {
    if (rail !== __fushiNavOuter) return button;
    const rect = () => {
        const at = __fushiClientRect(button);
        const card = __fushiNavCtx.card;
        const own = __fushiClientRect(rail.host);
        // 弹窗在 iframe 里时，坐标从外层文档换算到弹窗里。
        const foreign = rail.host.ownerDocument !== document;
        const dx = foreign ? rail.box.left - card.left - own.left : 0;
        const dy = foreign ? rail.box.top - card.top - own.top : 0;
        const left = foreign ? 0 : card.left;
        const top = foreign ? 0 : card.top;
        const clamp = (v, lo, size) => Math.max(lo + 8, Math.min(lo + size - 12, v));
        const x = clamp(at.left + dx, left, card.width);
        const y = tall ? top + 4 : clamp(at.top + dy, top, card.height);
        return { left: x, right: x + 4, top: y, bottom: y + 4, width: 4, height: 4, x, y };
    };
    return { getBoundingClientRect: rect };
}

// 开 / 关 [button] 的菜单；已经是它开着的就收起，返回 null。
function __fushiRailToggleMenu(rail, button, spec) {
    if (__fushiTocMenu && __fushiTocMenu.kind === 'nav' && __fushiTocMenu.owner === button) {
        __fushiTocCloseMenu();
        return null;
    }
    __fushiRailTip(rail, null);
    const menu = __fushiTocOpenMenu(__fushiRailAnchor(rail, button, spec.tall === true), Object.assign({ kind: 'nav' }, spec));
    const mark = (open) => {
        button.classList.toggle('open', open);
        button.setAttribute('aria-expanded', open ? 'true' : 'false');
    };
    __fushiTocMenu.owner = button;
    __fushiTocMenu.onClose = () => mark(false);
    mark(true);
    return menu;
}

function __fushiRailEndMenu(rail, button) {
    return !!__fushiRailToggleMenu(rail, button, {
        ariaLabel: __fushiNavLabel('more'),
        rows: ['top', 'bottom'].map((action) => ({
            kind: 'item', label: __fushiNavLabel(action), icon: NAV_GLYPHS[action], dim: !rail.state.can[action],
            onActivate: () => { __fushiTocCloseMenu(); window.fushiPopupJump(action); },
        })),
    });
}

// 列表里的行。词条的内容要解析释义，打开时才取。
function __fushiRailListRows(rail, kind) {
    const state = rail.state;
    if (kind === 'dictionaries') {
        return state.dicts.map((dict, index) => ({
            kind: 'item', label: dict.name, current: index === state.dictIndex,
            onActivate: () => { __fushiTocCloseMenu(); window.fushiPopupJumpToDictionary(index); },
        }));
    }
    return window.fushiPopupJumpEntries().map((entry, index) => ({
        kind: 'item', label: entry.term, note: entry.reading, detail: entry.gloss, current: index === state.entryIndex,
        lang: window.__fushiLookupLanguage || '',
        meta: entry.dicts ? __fushiTocText('NavEntryDictionaries', '{count} dict.', { count: entry.dicts }) : '',
        onActivate: () => { __fushiTocCloseMenu(); window.fushiPopupJumpToEntry(index); },
    }));
}

// 词典 / 词条列表：顶上切换两张列表，右边到顶 / 到底；多了才有筛选框，边打边筛，回车跳第一个。
function __fushiRailListMenu(rail, button, kind) {
    const parts = __fushiRailParts(rail.state);
    const menu = __fushiRailToggleMenu(rail, button, { ariaLabel: __fushiRailListLabel(kind), rows: [], tall: true });
    if (!menu) return true;
    menu.classList.add('is-nav-list');
    const list = menu.querySelector('.fushi-toc-list');
    const bar = el('div', { className: 'fushi-nav-bar' });
    const tabs = el('div', { className: 'fushi-nav-tabs', role: 'tablist' });
    const show = (next) => {
        menu.setAttribute('aria-label', __fushiRailListLabel(next));
        for (const tab of tabs.children) tab.setAttribute('aria-selected', tab.dataset.list === next ? 'true' : 'false');
        list.textContent = '';
        list.scrollTop = 0;
        __fushiTocRenderRows(list, __fushiRailListRows(rail, next), null);
        menu.querySelectorAll('.fushi-nav-filter').forEach((old) => old.remove());
        const rows = Array.from(list.children);
        menu.classList.toggle('is-nav-dicts', next === 'dictionaries' && rows.length >= RAIL_FILTER_FROM);
        const input = rows.length >= RAIL_FILTER_FROM ? __fushiRailFilter(next, rows) : null;
        if (input) menu.insertBefore(input, list);
        __fushiTocPositionMenu(menu, __fushiTocMenu.anchor, next === 'dictionaries' ? 560 : 340);
        __fushiTocMenuFocus(menu, rows.find((row) => row.classList.contains('is-current')) || rows[0]);
        if (input && !__fushiNavTouch()) input.focus({ preventScroll: true });
    };
    for (const [name, wanted, label, total] of [
        ['dictionaries', parts.dictionary, __fushiTocText('NavCaptionDictionary', 'Dict'), rail.state.dictTotal],
        ['entries', parts.entry, __fushiTocText('NavCaptionEntry', 'Entry'), rail.state.entryTotal]]) {
        if (!wanted) continue;
        const tab = el('button', { className: 'fushi-nav-tab', type: 'button', role: 'tab', textContent: label + ' ' + total,
            onclick: () => show(name) });
        tab.dataset.list = name;
        tabs.appendChild(tab);
    }
    bar.appendChild(tabs);
    if (parts.end) {
        for (const action of ['top', 'bottom']) {
            const end = el('button', { className: 'inline-action-button fushi-nav-end', type: 'button',
                onclick: () => { __fushiTocCloseMenu(); window.fushiPopupJump(action); } });
            setButtonIcon(end, NAV_GLYPHS[action]);
            end.dataset.nav = action;
            end.disabled = !rail.state.can[action];
            end.title = __fushiNavLabel(action);
            end.setAttribute('aria-label', __fushiNavLabel(action));
            bar.appendChild(end);
        }
    }
    menu.insertBefore(bar, list);
    // 左右键换列表；打字时留给输入框。回车 / 空格按在这一排的按钮上是按钮自己的激活。
    menu.addEventListener('keydown', (e) => {
        const onInput = e.target && e.target.tagName === 'INPUT';
        if (!onInput && (e.key === 'ArrowLeft' || e.key === 'ArrowRight') && tabs.children.length > 1) {
            const other = Array.from(tabs.children).find((tab) => tab.getAttribute('aria-selected') !== 'true');
            e.preventDefault();
            e.stopImmediatePropagation();
            show(other.dataset.list);
        } else if ((e.key === 'Enter' || e.key === ' ') && bar.contains(e.target)) {
            e.stopImmediatePropagation();
        }
    }, true);
    show(kind);
    return true;
}

function __fushiRailListLabel(kind) {
    return kind === 'dictionaries' ? __fushiTocText('NavChooseDictionary', 'Choose dictionary')
        : __fushiTocText('NavChooseEntry', 'Choose entry');
}

function __fushiRailFilter(kind, rows) {
    const label = kind === 'dictionaries' ? __fushiTocText('NavDictionaryFilter', 'Filter dictionaries')
        : __fushiTocText('NavEntryFilter', 'Filter entries');
    const input = el('input', { className: 'fushi-nav-filter', type: 'text', placeholder: label });
    input.setAttribute('aria-label', label);
    input.setAttribute('autocomplete', 'off');
    input.addEventListener('input', () => {
        const want = __fushiTocNorm(input.value).toLowerCase();
        for (const row of rows) {
            row.hidden = !!want && !__fushiTocNorm(row.textContent).toLowerCase().includes(want);
            if (row.hidden) row.removeAttribute('data-focusable'); else row.setAttribute('data-focusable', '1');
        }
    });
    input.addEventListener('keydown', (e) => {
        if (e.key === 'Escape' || e.key === 'ArrowDown' || e.key === 'Tab') return;
        e.stopPropagation();
        const first = e.key === 'Enter' && !e.isComposing && rows.find((row) => !row.hidden);
        if (first) { e.preventDefault(); first.__fushiActivate(); }
    });
    return input;
}

// 结构（样式 / 方向 / 有哪几段 / 词典名）变了才重建，其余只改文字和状态。
function __fushiRailUpdate(rail, state, box) {
    const plan = box.plan;
    const parts = __fushiRailParts(state);
    const skin = __fushiRailSkin();
    const touch = __fushiNavTouch();
    const size = touch ? RAIL_SIZES.touch : RAIL_SIZES.mouse;
    rail.state = state;
    rail.box = box;
    if (rail.pending >= state.dictTotal) rail.pending = -1;
    const key = JSON.stringify([plan.style, plan.vertical, plan.labels, parts, skin.apple,
        plan.style === 'tabs' ? state.dicts.map((d) => d.name) : 0]);
    if (key !== rail.key) {
        rail.key = key;
        __fushiRailBuild(rail, plan, parts);
    }
    rail.body.className = ['rail', plan.style, plan.vertical ? 'v' : 'h', box.side === 'left' ? 'left' : '',
        box.side === 'bottom' ? 'below' : '', skin.eink ? 'eink' : skin.apple ? 'apple' : '',
        skin.still ? 'still' : '', rail.backed ? 'backed' : '', skin.solid ? 'solid' : ''].filter(Boolean).join(' ');
    const colors = Object.assign({ back: getComputedStyle(__fushiContainer()).getPropertyValue('--background-color').trim() || '#fff' }, __fushiRailColors(skin));
    for (const name of Object.keys(colors)) rail.host.style.setProperty('--r-' + name, colors[name]);
    const px = { btn: plan.button, label: size.label, tab: size.tab, entry: size.entry };
    for (const name of Object.keys(px)) rail.host.style.setProperty('--r-' + name, px[name] + 'px');
    const parentZoom = box.parentZoom > 0 ? box.parentZoom : 1;
    rail.host.style.zoom = String(plan.scale / parentZoom);
    rail.host.style.width = box.width / plan.scale + 'px';
    rail.host.style.height = box.height / plan.scale + 'px';
    rail.host.setAttribute('aria-label', __fushiTocText('NavButtons', 'Jump buttons'));
    __fushiRailPaint(rail);
}

function __fushiRailBuild(rail, plan, parts) {
    const doc = rail.host.ownerDocument;
    const nodes = [];
    const jump = (action) => __fushiRailButton(rail, 'btn', action, NAV_GLYPHS[action], () => window.fushiPopupJump(action));
    const segment = (prev, kind, next) => [jump(prev), ...(plan.labels ? [__fushiRailLabelNode(rail, kind)] : []), jump(next)];
    if (plan.style === 'tabs') {
        if (parts.entry) {
            const entry = doc.createElement('div');
            entry.className = 'entry';
            entry.append(...segment('prev', 'entries', 'next'));
            nodes.push(entry);
        }
        const list = doc.createElement('div');
        list.className = 'list';
        rail.state.dicts.forEach((dict, index) => {
            const tab = __fushiRailButton(rail, 'tab', 'dict:' + index, null, () => window.fushiPopupJumpToDictionary(index));
            tab.textContent = dict.name;
            list.appendChild(tab);
        });
        list.addEventListener('wheel', (e) => {
            e.stopPropagation();
            if (!plan.vertical) { list.scrollLeft += e.deltaY; e.preventDefault(); }
        }, { passive: false });
        nodes.push(list);
        if (parts.end) {
            const end = __fushiRailButton(rail, 'end', 'ends', 'navMore', () => __fushiRailEndMenu(rail, end));
            nodes.push(end);
        }
    } else if (!parts.dictionary && !parts.entry) {
        const seg = doc.createElement('div');
        seg.className = 'seg';
        seg.append(jump('top'), jump('bottom'));
        nodes.push(seg);
    } else {
        const capsule = (...buttons) => {
            const seg = doc.createElement('div');
            seg.className = 'seg';
            seg.append(...buttons);
            nodes.push(seg);
        };
        if (parts.dictionary) capsule(...segment('dictprev', 'dictionaries', 'dictnext'));
        if (parts.entry) capsule(...segment('prev', 'entries', 'next'));
    }
    rail.body.replaceChildren(...nodes);
    rail.now = null;
}

function __fushiRailPaint(rail) {
    const state = rail.state;
    const set = (node, name, value) => { if (node.getAttribute(name) !== value) node.setAttribute(name, value); };
    rail.body.querySelectorAll('button').forEach((button) => {
        const action = button.dataset.nav;
        if (action in state.can) set(button, 'aria-disabled', state.can[action] ? 'false' : 'true');
        set(button, 'aria-label', __fushiRailTipText(rail, action));
        if (action === 'dictionaries' || action === 'entries') {
            const dict = action === 'dictionaries';
            const index = dict ? (rail.pending >= 0 ? rail.pending : state.dictIndex) : state.entryIndex;
            const total = dict ? state.dictTotal : state.entryTotal;
            const text = __fushiRailCount(dict, index + 1, total);
            // 「词典 2/8」竖着分两行：数字前面是名字，后面是数。
            const split = text.search(/\s*\d/);
            const [name, number] = button.children;
            const lines = split > 0 ? [text.slice(0, split).trim(), text.slice(split).trim()] : ['', text];
            if (name.textContent !== lines[0]) name.textContent = lines[0];
            if (number.textContent !== lines[1]) number.textContent = lines[1];
            button.classList.toggle('pending', dict && rail.pending >= 0);
            set(button, 'aria-label', text);
        } else if (button.classList.contains('tab')) {
            const index = Number(action.slice(5));
            const now = index === state.dictIndex;
            button.classList.toggle('now', now);
            button.classList.toggle('seen', !now && state.dicts[index].onScreen);
            set(button, 'aria-current', now ? 'true' : 'false');
            if (now && rail.now !== index) {
                rail.now = index;
                const list = button.parentNode;
                list.scrollTop = button.offsetTop - list.offsetTop - (list.clientHeight - button.offsetHeight) / 2;
                list.scrollLeft = button.offsetLeft - list.offsetLeft - (list.clientWidth - button.offsetWidth) / 2;
            }
        }
    });
}

function __fushiRailRemove(rail) {
    if (!rail) return;
    clearTimeout(rail.timer);
    rail.pending = -1;
    if (rail.tip.parentNode && rail.tip.parentNode !== rail.root) rail.tip.remove();
    rail.tip.classList.remove('on');
    if (rail.host.parentNode) rail.host.remove();
}

// ---------- 按住上下拖 ----------
// 宿主存不了（没有写设置的桥）就不给拖：松手又弹回去比不能拖更糟。
function __fushiRailDragStart(rail, e) {
    const slack = rail.box ? rail.box.slack : 0;
    rail.dragged = false;
    if (!(slack > 0) || e.button > 0 || !__fushiSettingsHostKind()) return;
    const view = rail.host.ownerDocument.defaultView;
    const start = { y: e.screenY, ratio: __fushiNavRatio(), id: e.pointerId };
    const move = (ev) => {
        if (ev.pointerId !== start.id) return;
        const dy = ev.screenY - start.y;
        if (!rail.dragged && Math.abs(dy) < NAV_DRAG_SLOP) return;
        rail.dragged = true;
        __fushiNavDragging = true;
        if (rail.stopHold) rail.stopHold();
        __fushiRailTip(rail, null);
        ev.preventDefault();
        window.popupNavPosition = Math.min(1, Math.max(0, start.ratio + dy / slack)) * 100;
        __fushiNavReposition();
    };
    const end = (ev) => {
        if (ev.pointerId !== start.id) return;
        view.removeEventListener('pointermove', move, true);
        view.removeEventListener('pointerup', end, true);
        view.removeEventListener('pointercancel', end, true);
        if (!rail.dragged) return;
        __fushiNavDragging = false;
        // 松手后浏览器还会补一次 click：等它过去再认点按。
        setTimeout(() => { rail.dragged = false; }, 0);
        window.popupNavPosition = Math.round(window.popupNavPosition);
        __fushiWritePopupSetting(NAV_POSITION_SETTING, window.popupNavPosition);
    };
    view.addEventListener('pointermove', move, true);
    view.addEventListener('pointerup', end, true);
    view.addEventListener('pointercancel', end, true);
}

function __fushiNavReposition() {
    if (__fushiNavCtx && __fushiNavPlacement === 'outside') __fushiNavCtx.onChange();
    else __fushiNavUpdate();
}

// ---------- 画在外面 ----------
// 宿主量过四周，告诉网页画不画得出去。
window.fushiNavSetPlacement = function (placement) {
    const next = placement === 'outside' ? 'outside' : 'inline';
    if (next === __fushiNavPlacement) return false;
    __fushiNavPlacement = next;
    __fushiNavUpdate();
    return true;
};

// 应用外查词窗与浏览器扩展：宿主摆好卡片后调，返回跳转条占的矩形（没画返回 null）。四面都放不下时经
// ctx.onYield(card) 让宿主把卡片收成给它的矩形；宿主没给 onYield 就画在弹窗里。
window.fushiNavOutside = {
    sync(ctx) {
        __fushiNavCtx = ctx;
        const scroller = __fushiPopupScroller();
        const state = ctx.hidden ? { visible: false } : __fushiNavState(scroller);
        __fushiNavSizeKey = __fushiNavKeyOf(state);
        if (!state.visible) {
            __fushiRailRemove(__fushiNavOuter);
            return null;
        }
        const parts = __fushiRailParts(state);
        const touch = __fushiNavTouch();
        const style = window.popupNavTabs === true ? 'tabs' : 'bar';
        const at = (scale) => ({
            card: ctx.card, area: ctx.area, avoid: ctx.avoid,
            left: window.popupNavLeft === true, ratio: __fushiNavRatio(),
            plan: (vertical, max) => __fushiRailPlan(style, vertical, max, parts, state.dictTotal, touch, scale),
        });
        let box = __fushiRailFit(touch, (scale) => __fushiRailPlace(at(scale)));
        if (!box && ctx.onYield) {
            const yielded = __fushiRailFit(touch, (scale) => __fushiRailYield(at(scale)));
            if (yielded) {
                box = yielded.box;
                ctx.onYield(yielded.card);
            }
        }
        window.fushiNavSetPlacement(box ? 'outside' : 'inline');
        if (!box) {
            __fushiRailRemove(__fushiNavOuter);
            return null;
        }
        const doc = ctx.parent.ownerDocument;
        if (!__fushiNavOuter || __fushiNavOuter.host.ownerDocument !== doc) {
            __fushiRailRemove(__fushiNavOuter);
            __fushiNavOuter = __fushiRailCreate(doc);
        }
        const rail = __fushiNavOuter;
        rail.backed = !!ctx.radius;
        __fushiRailUpdate(rail, state, box);
        const s = rail.host.style;
        s.position = ctx.fixed ? 'fixed' : 'absolute';
        // zoom 也乘自己的 left / top。
        s.left = box.left / box.plan.scale + 'px';
        s.top = box.top / box.plan.scale + 'px';
        s.zIndex = '2147483647';
        if (ctx.radius) { s.setProperty('--r-radius', `calc(${ctx.radius} / ${box.plan.scale})`); s.setProperty('--r-shadow', 'none'); }
        if (rail.host.parentNode !== ctx.parent) ctx.parent.appendChild(rail.host);
        return { left: box.left, top: box.top, width: box.width, height: box.height };
    },
    remove() {
        __fushiNavCtx = null;
        __fushiRailRemove(__fushiNavOuter);
        __fushiNavOuter = null;
        __fushiNavPlacement = 'inline';
    },
    host: () => (__fushiNavOuter && __fushiNavOuter.host.isConnected ? __fushiNavOuter.host : null),
};

// 决定跳转条多大的几样：变了要宿主重摆。
function __fushiNavKeyOf(state) {
    return state.visible ? JSON.stringify([state.dictTotal, state.entryTotal, window.popupNavTabs === true,
        window.popupNavLeft === true, __fushiNavGroups().map(([name]) => name), window.popupNavPosition, window.popupNavSize]) : '';
}

// ---------- 画在网页里 ----------
// 正文上方单独一行，与内容内搜索条同一种粘顶：词条头、词典标题的粘顶线让到它下面（--fushi-nav-row）。
function __fushiNavRowHeight() {
    return __fushiNavBar && __fushiNavBar.isConnected ? __fushiElementLayoutHeight(__fushiNavBar) : 0;
}

function __fushiNavLayoutInline(scroller, state) {
    const container = __fushiContainer();
    const zoom = __fushiPopupContentZoom();
    const width = (__fushiIsDocScroller(scroller) ? document.documentElement.clientWidth : scroller.clientWidth * zoom);
    const style = window.popupNavTabs === true ? 'tabs' : 'bar';
    const touch = __fushiNavTouch();
    const plan = __fushiRailFit(touch, (scale) =>
        __fushiRailPlan(style, false, width - 16, __fushiRailParts(state), state.dictTotal, touch, scale));
    if (!plan) return false;
    if (!__fushiNavBar) {
        __fushiNavBar = el('div', {});
        __fushiNavInner = __fushiRailCreate(document);
        __fushiNavBar.appendChild(__fushiNavInner.host);
        __fushiOwnDrags(__fushiNavBar);
    }
    const bar = __fushiNavBar;
    bar.className = 'fushi-nav' + (window.popupNavLeft === true ? ' is-left' : '');
    // 按钮大小按视觉 px 定，不随弹窗缩放：parentZoom 记在 box 里，滚动刷态重进 __fushiRailUpdate
    // 时沿用同一换算，不再把 / zoom 冲回 plan.scale 导致按钮排向下溢出盖住吸顶头（#6278）。
    __fushiRailUpdate(__fushiNavInner, state,
        { left: 0, top: 0, width: plan.width, height: plan.height, side: 'top', slack: 0, plan, parentZoom: zoom });
    const rowHeight = (plan.height + 8) / zoom + 'px';
    bar.style.height = rowHeight;
    __fushiMountTopBar(bar);
    __fushiNavSetRow(container, rowHeight);
    return true;
}

// 只在挂上 / 摘下那一刻写：自定义属性会继承，改一次整页节点都要重算样式。
function __fushiNavSetRow(container, height) {
    const nodes = [container, __fushiFind && __fushiFind.bar];
    for (const node of nodes) {
        const style = node && node.style;
        if (!style || typeof style.setProperty !== 'function' || style.getPropertyValue('--fushi-nav-row') === height) continue;
        if (height) style.setProperty('--fushi-nav-row', height); else style.removeProperty('--fushi-nav-row');
    }
}

// 文档宿主：容器后面垫出宿主悬浮控件占的高度，正文末尾才滚得到它上边。
function __fushiNavSyncSpacer(scroller) {
    const container = __fushiContainer();
    const cover = (window.__fushiBottomCoverPx || 0) / __fushiPopupContentZoom();
    const height = __fushiNavEntries().length ? cover : 0;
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
    __fushiNavSetRow(__fushiContainer(), '');
}

// 该有就画、不该有就摘，并重算尺寸与可点状态。幂等：渲染、增量追加、改宽、内容变高都调它。
function __fushiNavUpdate() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    const scroller = __fushiPopupScroller();
    if (scroller) {
        const state = __fushiNavState(scroller);
        if (!state.visible && __fushiTocMenu && __fushiTocMenu.kind === 'nav') __fushiTocCloseMenu();
        if (!(state.visible && __fushiNavPlacement === 'inline' && __fushiNavLayoutInline(scroller, state))) {
            __fushiNavUnmount();
        }
        __fushiNavPublish(state);
        if (window.popupNavButtons === true || __fushiNavSpacer || window.__fushiBottomCoverPx) __fushiNavSyncSpacer(scroller);
    }
    if (window.popupNavButtons === true) __fushiNavObserve(container);
    __fushiNavStickBottom(true);
}
window.__fushiNavUpdate = __fushiNavUpdate;

// 状态交给画在外面的那一根：尺寸变了请宿主重摆，否则就地改；app 则报给 Flutter。
function __fushiNavPublish(state) {
    if (__fushiNavCtx) {
        if (__fushiNavCtx.hidden) return;
        if (__fushiNavKeyOf(state) !== __fushiNavSizeKey) __fushiNavCtx.onChange();
        else if (__fushiNavOuter && __fushiNavOuter.host.isConnected && state.visible) {
            __fushiRailUpdate(__fushiNavOuter, state, __fushiNavOuter.box);
        }
        return;
    }
    if (window.__fushiRoot || !fushiHasBridge('popupNavState') || !window.flutter_inappwebview) return;
    const sent = JSON.stringify(state);
    if (sent === __fushiNavSent) return;
    __fushiNavSent = sent;
    __fushiPopupBridge.callHandler('popupNavState', state);
}

window.__fushiNavRefreshIcons = function () {
    for (const rail of [__fushiNavInner, __fushiNavOuter]) if (rail) rail.key = '';
    __fushiNavUpdate();
};

function __fushiNavRefreshState() {
    const scroller = __fushiPopupScroller();
    if (!scroller) return;
    const state = __fushiNavState(scroller);
    if (__fushiNavBar && __fushiNavBar.isConnected && state.visible) {
        if (!__fushiNavInner.box || __fushiNavInner.box.parentZoom !== __fushiPopupContentZoom()) {
            __fushiNavLayoutInline(scroller, state);
        } else {
            __fushiRailUpdate(__fushiNavInner, state, __fushiNavInner.box);
        }
    }
    __fushiNavPublish(state);
}

function __fushiNavScheduleState() {
    if (__fushiNavRaf || window.popupNavButtons !== true || typeof requestAnimationFrame !== 'function') return;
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

// 新一轮查词：落点、贴底都属于上一轮。
function __fushiNavReset() {
    __fushiNavCursor = null;
    __fushiNavFollowBottom = false;
    __fushiRailRemove(__fushiNavOuter);
    __fushiNavSizeKey = '';
    __fushiNavUnmount();
}

// 用户自己动了滚动位置：落点作废、不再贴底。点跳转条（或它的菜单）里面不算。
function __fushiNavReleaseCursor(e) {
    if (__fushiNavDragging || (!__fushiNavCursor && !__fushiNavFollowBottom)) return;
    const path = e && typeof e.composedPath === 'function' ? e.composedPath() : [];
    const rails = [__fushiNavInner, __fushiNavOuter].filter(Boolean);
    if (rails.some((rail) => path.includes(rail.host)) && (!e || e.type === 'pointerdown' || e.type === 'keydown')) return;
    if (__fushiTocMenu && __fushiTocMenu.kind === 'nav' && path.includes(__fushiTocMenu.menu)) return;
    __fushiNavCursor = null;
    __fushiNavFollowBottom = false;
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
