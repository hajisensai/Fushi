// ===== 侧边跳转按钮排（反馈 MDu3nqGVHc；2026-12-25 从底部横排改成右侧竖排）=====
// 上 / 下一个词典 | 上 / 下一个词条 | 到顶 / 到底，开关是设置「显示跳转按钮」
// （window.popupNavButtons，扩展经 theme 的 --fushi-popup-nav）。app 内弹窗、查词页、app 外
// 查词窗与浏览器扩展共用这一份；四个新动作（dictprev / dictnext / top / bottom）也是快捷键的
// 执行体，不依赖按钮排开着。
// 平时只是右侧边缘的一个小把手，点开才在原地展开成细竖条，用户滚动 / 点别处又收回去。两种形态
// 都浮在正文上，不给正文让位、不铺底色：出不出现、展不展开都不改变正文的宽高。
//   · 文档自己滚的宿主：position:fixed，按可见高度居中（app 内 WebView 比外壳高，见
//     __fushiVisibleViewportHeight）；
//   · 元素在滚的宿主（扩展）：词条容器的最后一个孩子，零高的 position:sticky 贴底，胶囊从它往上摆。
const NAV_GLYPHS = {
    dictprev: 'chevronUp',
    dictnext: 'chevronDown',
    prev: 'navEntryPrev',
    next: 'navEntryNext',
    top: 'navTop',
    bottom: 'navBottom',
};
// 胶囊的尺寸（视觉 px）：离边、上下内边距、一条分隔（1px 线 + 上下各 4）。
const NAV_INSET = 2;
const NAV_PAD = 4;
const NAV_SEP = 9;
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
    return scroller.scrollHeight > scroller.clientHeight + 8;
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
        else if (action === 'expand') __fushiNavExpand(button);
        else window.fushiPopupJump(action);
    });
    return button;
}

function __fushiNavExpand(button) {
    const focused = button.getRootNode().activeElement === button;
    __fushiNavExpanded = true;
    __fushiNavUpdate();
    // 键盘点开的：把手随即隐藏，焦点交给第一颗能走的按钮。
    const first = focused && __fushiNavBar.querySelector('.fushi-nav-btn[aria-disabled="false"]');
    if (first) first.focus({ preventScroll: true });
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

// 尺寸按视觉 px 定，不随弹窗缩放。看得见的条尽量细，触屏的命中区往左隐形外扩（bleed）。
function __fushiNavLayout(bar, scroller) {
    const zoom = __fushiPopupContentZoom();
    const html = document.documentElement;
    const touch = html.classList.contains('fushi-touch') || isCoarsePointerType();
    const doc = __fushiIsDocScroller(scroller);
    const viewHeight = doc ? __fushiVisibleViewportHeight()
        : Math.min(scroller.clientHeight, __fushiContainer().offsetHeight) * zoom;
    const viewWidth = doc ? (window.innerWidth || 0) : scroller.clientWidth * zoom;
    const room = viewHeight - 2 * NAV_INSET;
    const folded = !__fushiNavExpanded;
    const button = folded ? (touch ? 48 : 36) : touch ? 40 : 28;
    const full = button * 6 + NAV_SEP * 2 + NAV_PAD * 2;
    const short = button * 5 + NAV_PAD * 2;
    // 竖着放不下六颗：到顶 / 到底收进「⋯」；五颗也放不下：横着展开。
    const row = !folded && room < short;
    const narrow = row ? viewWidth - 2 * NAV_INSET < full : !folded && room < full;
    const width = folded ? 16 : row ? button : touch ? 32 : 28;
    const hit = folded ? (touch ? 40 : 22) : touch && !row ? 48 : width;
    bar.className = 'fushi-nav' + (doc ? '' : ' is-sticky') + (folded ? ' is-folded' : '')
        + (row ? ' is-row' : '') + (narrow ? ' is-narrow' : '');
    __fushiTocSkinOf(bar);
    bar.classList.toggle('is-touch', touch);
    const height = folded || row ? button : narrow ? short : full;
    const hidden = doc ? Math.max(0, (window.innerHeight || 0) - viewHeight) : 0;
    const set = (name, px) => bar.style.setProperty(name, px / zoom + 'px');
    set('--fushi-nav-btn', button);
    set('--fushi-nav-hit', hit);
    set('--fushi-nav-bleed', hit - width);
    set('--fushi-nav-icon', folded ? 14 : 18);
    set('--fushi-nav-unit', 1);
    set('--fushi-nav-inset', NAV_INSET);
    set('--fushi-nav-bottom', hidden + Math.max(0, (viewHeight - height) / 2));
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
    if (__fushiTocMenu && __fushiTocMenu.kind === 'nav') __fushiTocCloseMenu();
}

// 该有就挂上、不该有就摘掉，并重算尺寸与可点状态。幂等：渲染、增量追加、改宽、内容变高都调它。
function __fushiNavUpdate() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    if (window.popupNavButtons !== true) {
        __fushiNavUnmount();
        if (__fushiNavSpacer || window.__fushiBottomCoverPx) __fushiNavSyncSpacer(__fushiPopupScroller());
        if (__fushiNavFollowBottom) __fushiNavStickBottom(true);
        return;
    }
    const scroller = __fushiPopupScroller();
    if (!scroller || !__fushiNavWanted(scroller)) {
        __fushiNavUnmount();
        if (scroller) __fushiNavSyncSpacer(scroller);
    } else {
        if (!__fushiNavBar) __fushiNavBar = __fushiNavBuild();
        const bar = __fushiNavBar;
        bar.setAttribute('aria-label', __fushiTocText('NavButtons', 'Jump buttons'));
        bar.querySelectorAll('.fushi-nav-btn').forEach((b) =>
            setInlineButtonTip(b, b.dataset.nav === 'expand'
                ? __fushiTocText('NavButtons', 'Jump buttons') : __fushiNavLabel(b.dataset.nav)));
        __fushiNavLayout(bar, scroller);
        __fushiNavMount(bar, scroller);
        __fushiNavSyncSpacer(scroller);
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
