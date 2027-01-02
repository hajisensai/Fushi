// ── 词典翻阅：整条阅读呈现 + 查词结果里的「翻阅」桥（spec docs/specs/2026-12-10-mdx-browse-mode.md §6–§7）──
//
// 整条阅读（article）：翻阅页的阅读区复用本文件渲染一个键的全部记录。宿主每次推送前调
// __fushiSetArticle({dictionary, vertical, scale})：不画词头卡片头与词典折叠（词典标识与词头
// 在宿主工具栏里），该词典强制展开；正文链接交原始 href 给宿主（onEntryLink）；竖排时正文根
// 整屏高、右→左横向滚动，滚轮 / 方向键 / 翻页键按视口宽翻页（只用 scrollBy + 读尺寸，不读
// scrollLeft 的正负号：竖排 RTL 横向滚动的 scrollLeft 口径各引擎不同）。查词弹窗从不调它，
// 行为逐字不变。沙箱消息要用的状态读取与 frame 回报处理在沙箱段落里（__fushiArticleState 起）。

const __FUSHI_ARTICLE_STYLE = `
html.fushi-article #entries-container .entry-header,
html.fushi-article #entries-container .entry-head-tools,
html.fushi-article #entries-container summary.dict-label { display: none !important; }
/* 阅读区就是书页，不套查词弹窗的词典卡片。 */
html.fushi-article #entries-container .glossary-group {
    padding: 0 !important;
    border: 0 !important;
    border-radius: 0 !important;
    background: none !important;
    box-shadow: none !important;
}
html.fushi-article #fushi-article-empty { padding: 24px 16px; opacity: 0.7; text-align: center; }
html.fushi-article #entries-container { zoom: var(--fushi-article-scale, 1); }
/* 竖排从右沿起笔：留出书页的天头地脚与订口，不贴着边。 */
html.fushi-article #entries-container.fushi-article-vertical { padding-inline: 12px; padding-block-start: clamp(12px, 4vw, 56px); }
html.fushi-article-vertical, html.fushi-article-vertical body { height: 100%; overflow: hidden; }
html.fushi-article #entries-container.fushi-article-vertical {
    writing-mode: vertical-rl;
    /* 宿主给的竖排字形特性（Linux 引擎不自动开 vert，见 VerticalGlyphFeatures）。 */
    font-feature-settings: var(--fushi-article-vertical-features, normal);
    /* 正交流：竖排块在横排父级里的宽度默认随内容撑开（整条几千 px 宽、不滚动），
       必须钉成视口宽，横向溢出才落在它自己的滚动条上。zoom 之前的尺寸要除回倍数。 */
    width: calc(100% / var(--fushi-article-scale, 1));
    max-width: calc(100% / var(--fushi-article-scale, 1));
    height: calc(100vh / var(--fushi-article-page-zoom, 1) / var(--fushi-article-scale, 1));
    overflow-x: auto;
    overflow-y: hidden;
    box-sizing: border-box;
}
html.fushi-article #entries-container.fushi-article-vertical iframe.dict-script-sandbox {
    height: calc(100vh / var(--fushi-article-page-zoom, 1) / var(--fushi-article-scale, 1) - 38px) !important;
}
/* 竖排要横着拖着读：滚动条一直看得见，也够粗。 */
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar { height: 14px; }
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar-thumb {
    min-width: 64px;
    border-width: 3px;
    background-color: var(--popup-scrollbar-thumb, rgba(128, 128, 128, 0.42));
}
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar-thumb:hover,
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar-thumb:active {
    background-color: var(--popup-scrollbar-thumb-active, rgba(128, 128, 128, 0.64));
}
`;

// vh 不随 <html> 的 zoom（界面大小 × 词典字号，Ctrl+滚轮还会就地改）缩放：竖排的整屏高要除回去，
// 不然界面缩小时正文只占上面一截。
let __fushiArticleZoomObserver = null;
let __fushiArticleThemeObserver = null;
function __fushiArticleSyncPageZoom() {
    const root = document.documentElement;
    const zoom = String(__fushiPopupContentZoom());
    if (root.style.getPropertyValue('--fushi-article-page-zoom') !== zoom) {
        root.style.setProperty('--fushi-article-page-zoom', zoom);
    }
    if (!__fushiArticleZoomObserver && typeof MutationObserver === 'function') {
        __fushiArticleZoomObserver = new MutationObserver(__fushiArticleSyncPageZoom);
        __fushiArticleZoomObserver.observe(root, { attributes: true, attributeFilter: ['style'] });
    }
}

// 正文容器的宽度由宿主按视口钉死（__fushiApplyPopupViewport），换了字号倍数、进出整条阅读都要按新的
// 倍数重算。拖字号滑块时一帧只算一次。
let __fushiArticleWidthScale = 1;
let __fushiArticleWidthFrame = 0;
function __fushiArticleSyncWidth() {
    const scale = window.__fushiArticle ? window.__fushiArticle.scale : 1;
    if (scale === __fushiArticleWidthScale || typeof window.__fushiApplyPopupViewport !== 'function') return;
    if (__fushiArticleWidthFrame) return;
    __fushiArticleWidthFrame = requestAnimationFrame(() => {
        __fushiArticleWidthFrame = 0;
        __fushiArticleWidthScale = window.__fushiArticle ? window.__fushiArticle.scale : 1;
        window.__fushiApplyPopupViewport();
    });
}

window.__fushiSetArticle = function (options) {
    const opts = options && typeof options === 'object' ? options : null;
    const root = document.documentElement;
    if (!opts) {
        window.__fushiArticle = null;
        __fushiArticleReleaseHeld();
        __fushiArticleRenderedVertical = null;
        window.__fushiArticleHeldAnchor = null;
        __fushiArticleZoomObserver?.disconnect();
        __fushiArticleZoomObserver = null;
        __fushiArticleThemeObserver?.disconnect();
        __fushiArticleThemeObserver = null;
        __dictRestorePageBackground(__fushiArticleClearedBackgrounds);
        __fushiArticleBodies.clear();
        root.classList.remove('fushi-article');
        __fushiArticleApplyLayout();
        __fushiArticleSyncWidth();
        __fushiArticleSyncListeners();
        __fushiArticleSyncEmpty();
        return;
    }
    const scale = Number(opts.scale);
    const before = __fushiArticleState();
    const declaredVertical = opts.vertical === true;
    // 只是改字号 / 重发设置：这一页已经认定的排向留着（换词条由 __fushiArticleHold 重新起步）。
    const samePage = before && before.dictionary === `${opts.dictionary || ''}` &&
        before.declaredVertical === declaredVertical;
    window.__fushiArticle = {
        dictionary: `${opts.dictionary || ''}`,
        declaredVertical,
        vertical: samePage ? before.vertical : declaredVertical,
        scale: Number.isFinite(scale) && scale > 0 ? Math.min(Math.max(scale, 0.5), 3) : 1,
        emptyLabel: `${opts.emptyLabel || ''}`.slice(0, 200),
        verticalFeatures: `${opts.verticalFeatures || ''}`.slice(0, 200),
    };
    if (!document.getElementById('fushi-article-style')) {
        const style = document.createElement('style');
        style.id = 'fushi-article-style';
        style.textContent = __FUSHI_ARTICLE_STYLE;
        (document.head || root).appendChild(style);
    }
    root.classList.add('fushi-article');
    // 上一条的正文已经（或马上）换掉，不留着它们。
    __fushiArticleClearedBackgrounds.length = 0;
    __fushiArticleBodies.clear();
    if (!__fushiArticleThemeObserver && typeof MutationObserver === 'function') {
        __fushiArticleThemeObserver = new MutationObserver(__fushiArticleSyncBackgrounds);
        __fushiArticleThemeObserver.observe(root, { attributes: true, attributeFilter: ['data-theme'] });
    }
    __fushiArticleApplyLayout();
    root.style.setProperty('--fushi-article-scale', String(window.__fushiArticle.scale));
    root.style.setProperty(
        '--fushi-article-vertical-features', window.__fushiArticle.verticalFeatures || 'normal');
    __fushiArticleSyncPageZoom();
    __fushiArticleSyncWidth();
    // 阅读区只有这一本：它的记录一律展开（压过「折叠词典」设置，静态段重发也随之再补）。
    const dict = window.__fushiArticle.dictionary;
    const expanded = Array.isArray(window.expandedDictionaryNames)
        ? window.expandedDictionaryNames : [];
    if (dict && !expanded.includes(dict)) {
        window.expandedDictionaryNames = expanded.concat([dict]);
    }
    window.__fushiArticlePendingAnchor = null;
    window.__fushiArticleHeldAnchor = null;
    __fushiArticleSyncListeners();
    __fushiArticleSyncEmpty();
};

function __fushiArticleScroller() {
    const state = __fushiArticleState();
    if (state && state.vertical) return __fushiContainer();
    return document.scrollingElement || document.documentElement;
}

// 翻一页：dir > 0 往后读，< 0 往回。竖排往后读是向左。
window.__fushiArticlePage = function (dir) {
    const scroller = __fushiArticleScroller();
    if (!scroller) return;
    window.__fushiArticleHeldAnchor = null;
    const state = __fushiArticleState();
    const forward = dir > 0 ? 1 : -1;
    if (state && state.vertical) {
        const step = Math.max(1, Math.round(scroller.clientWidth * 0.9));
        scroller.scrollBy({ left: -forward * step, behavior: 'auto' });
    } else {
        const step = Math.max(1, Math.round((window.innerHeight || scroller.clientHeight) * 0.9));
        __fushiYieldReadingAnchor();
        scroller.scrollBy({ top: forward * step, behavior: 'auto' });
    }
};

// 竖排时宿主文档里的滚轮：纵向滚动量翻成横向（向下滚 = 往后读 = 向左）。
function __fushiArticleWheelBy(deltaX, deltaY, deltaMode) {
    const scroller = __fushiArticleScroller();
    if (!scroller) return;
    const unit = deltaMode === 1 ? 16 : (deltaMode === 2 ? scroller.clientWidth : 1);
    const dy = Number(deltaY) || 0;
    const dx = Number(deltaX) || 0;
    window.__fushiArticleHeldAnchor = null;
    const delta = Math.abs(dy) >= Math.abs(dx) ? -dy : dx;
    const clamped = Math.max(-4000, Math.min(4000, delta * unit));
    if (clamped) scroller.scrollBy({ left: clamped, behavior: 'auto' });
}

// BUG-1078 约定：wheel / keydown / touch 监听不常驻——扩展的 content script 在 <all_urls>
// 载入同一份 popup.js，顶层挂非 passive 的 wheel 会让每个网页的滚动退出合成器快速路径。
// 只在 __fushiSetArticle 进入整条阅读时挂、退出时摘（竖排才要 wheel）。
function __fushiArticleWheelListener(event) {
    const state = __fushiArticleState();
    if (!state || !state.vertical || event.ctrlKey) return;
    event.preventDefault();
    if (typeof event.stopImmediatePropagation === 'function') event.stopImmediatePropagation();
    __fushiArticleWheelBy(event.deltaX, event.deltaY, event.deltaMode);
}

function __fushiArticleKeyListener(event) {
    const state = __fushiArticleState();
    if (!state || event.ctrlKey || event.metaKey || event.altKey) return;
    let dir = 0;
    switch (event.key) {
        case 'PageDown': dir = 1; break;
        case 'PageUp': dir = -1; break;
        case ' ': dir = event.shiftKey ? -1 : 1; break;
        case 'ArrowLeft': dir = state.vertical ? 1 : 0; break;
        case 'ArrowRight': dir = state.vertical ? -1 : 0; break;
        default: dir = 0;
    }
    if (!dir) return;
    event.preventDefault();
    window.__fushiArticlePage(dir);
}

// 横排整条阅读的左右滑（窄屏词条页翻条）。WebView 在 Flutter 手势竞技场里声明了水平拖
// （TODO-896，框选要用），外层的手势检测器拿不到，只能在页面里认：单指、700ms 内、水平
// 位移 ≥ 64px 且至少是竖直位移的两倍、没有选区、起点不在能横向滚动的元素（宽表格）里。
// 左滑（dx < 0）= 往后读 = 1。
function __fushiArticleSwipeDir(start, x, y, now) {
    if (!start) return 0;
    const dx = x - start.x;
    const dy = y - start.y;
    if (now - start.at > 700) return 0;
    if (Math.abs(dx) < 64 || Math.abs(dx) < 2 * Math.abs(dy)) return 0;
    return dx < 0 ? 1 : -1;
}

function __fushiArticleInHorizontalScroller(node) {
    let el = node && node.nodeType === 1 ? node : (node && node.parentElement);
    for (; el && el !== document.documentElement && el !== document.body; el = el.parentElement) {
        const ox = getComputedStyle(el).overflowX;
        if ((ox === 'auto' || ox === 'scroll') && el.scrollWidth > el.clientWidth) return true;
    }
    return false;
}

let __fushiArticleTouch = null;

function __fushiArticleTouchStart(event) {
    const touch = event.touches && event.touches.length === 1 ? event.touches[0] : null;
    __fushiArticleTouch = touch && !__fushiArticleInHorizontalScroller(event.target)
        ? { x: touch.clientX, y: touch.clientY, at: Date.now() } : null;
}

function __fushiArticleTouchEnd(event) {
    const start = __fushiArticleTouch;
    __fushiArticleTouch = null;
    const touch = event.changedTouches && event.changedTouches[0];
    if (!start || !touch) return;
    const dir = __fushiArticleSwipeDir(start, touch.clientX, touch.clientY, Date.now());
    if (!dir) return;
    try {
        const sel = window.getSelection ? window.getSelection() : null;
        if (sel && !sel.isCollapsed) return;
    } catch (_) { /* 无选区 API */ }
    __fushiArticleSwipe(dir);
}

function __fushiArticleSwipe(dir) {
    const state = __fushiArticleState();
    if (!state || state.vertical) return;
    if (typeof window.flutter_inappwebview?.callHandler === 'function') {
        __fushiPopupBridge.callHandler('onArticleSwipe', dir > 0 ? 1 : -1);
    }
}

// 用户在宿主文档里动了手（滚动条、键盘、触摸）：定位过的锚点不再跟着版面变化重新对齐。
const __FUSHI_ARTICLE_RELEASE_EVENTS = ['wheel', 'pointerdown', 'touchstart', 'keydown'];
function __fushiArticleReleaseAnchor() {
    window.__fushiArticleHeldAnchor = null;
}

let __fushiArticleWheelAttached = false;
let __fushiArticleInputAttached = false;

function __fushiArticleSyncListeners() {
    if (typeof window === 'undefined' || typeof window.addEventListener !== 'function') return;
    const state = __fushiArticleState();
    const wantWheel = !!(state && state.vertical);
    if (wantWheel !== __fushiArticleWheelAttached) {
        if (wantWheel) {
            window.addEventListener('wheel', __fushiArticleWheelListener, { passive: false, capture: true });
        } else {
            window.removeEventListener('wheel', __fushiArticleWheelListener, true);
        }
        __fushiArticleWheelAttached = wantWheel;
    }
    const wantInput = !!state;
    if (wantInput !== __fushiArticleInputAttached) {
        if (wantInput) {
            window.addEventListener('keydown', __fushiArticleKeyListener, true);
            __FUSHI_ARTICLE_RELEASE_EVENTS.forEach((type) =>
                window.addEventListener(type, __fushiArticleReleaseAnchor, { passive: true, capture: true }));
            window.addEventListener('touchstart', __fushiArticleTouchStart, { passive: true });
            window.addEventListener('touchend', __fushiArticleTouchEnd, { passive: true });
        } else {
            window.removeEventListener('keydown', __fushiArticleKeyListener, true);
            __FUSHI_ARTICLE_RELEASE_EVENTS.forEach((type) =>
                window.removeEventListener(type, __fushiArticleReleaseAnchor, true));
            window.removeEventListener('touchstart', __fushiArticleTouchStart);
            window.removeEventListener('touchend', __fushiArticleTouchEnd);
            __fushiArticleTouch = null;
        }
        __fushiArticleInputAttached = wantInput;
    }
}

// 竖排：把视口坐标 rightX 处的列滚到阅读区右沿（往后读是向左，列的起点在右沿）。
function __fushiArticleRevealRight(rightX) {
    const scroller = __fushiArticleScroller();
    if (!scroller || !Number.isFinite(rightX)) return;
    scroller.scrollBy({
        left: (rightX - scroller.getBoundingClientRect().right) / __fushiElementScale(scroller),
        behavior: 'auto',
    });
}

// 宿主文档里的页内跳转目标：竖排时横向定位并返回 true；横排返回 false 交给纵向滚动。
function __fushiArticleRevealElement(element) {
    const state = __fushiArticleState();
    if (!state || !state.vertical || !element) return false;
    __fushiArticleRevealRight(element.getBoundingClientRect().right);
    return true;
}

// 滚到词条里的锚点（entry://X#id 打开后，或同一词条内的 entry://当前键#id）。先在宿主文档里
// 找；正文在沙箱 frame 里时请各 frame 回报位置（frame 还没载完的，由它的 articleReady 再问）。
window.__fushiArticleScrollTo = function (id) {
    const anchorId = `${id || ''}`;
    if (!anchorId) return false;
    const container = __fushiContainer();
    if (!container) return false;
    window.__fushiArticleHeldAnchor = null;
    const escaped = typeof CSS !== 'undefined' && CSS.escape ? CSS.escape(anchorId)
        : anchorId.replace(/["\\]/g, '\\$&');
    const local = container.querySelector(`[id="${escaped}"], [name="${escaped}"]`);
    // 还在等沙箱的静态副本马上要撤掉，跳到它上面等于没跳：留给沙箱（__fushiArticlePendingAnchor）。
    if (local && !__dictSandboxIsPending(local)) {
        window.__fushiArticlePendingAnchor = null;
        if (!__fushiArticleRevealElement(local) && typeof local.scrollIntoView === 'function') {
            __fushiBeginReadingJump();
            local.scrollIntoView({ block: 'start', inline: 'start' });
            __fushiAnchorJumpTarget(local);
        }
        return true;
    }
    window.__fushiArticlePendingAnchor = anchorId;
    container.querySelectorAll('iframe.dict-script-sandbox').forEach(
        (frame) => __fushiArticleAskFrameForAnchor(frame, anchorId));
    return false;
};

// ── 「翻阅」桥：查词结果里每本可翻阅词典的分组头部「在 X 中翻阅 ↗」、底部「本词典还有」──
//
// 宿主（只有查词页结果区）推 __fushiSetBrowseBridge({dicts, labels})，渲染完成后与候选到达时
// 调 __fushiDecorateBrowseBridges() 幂等地补上按钮；候选由宿主在渲染之后单独检索再推
// （__fushiSetBrowseCandidates），绝不拖慢查词本身。没推过桥（弹窗、扩展）时什么都不画。
window.__fushiSetBrowseBridge = function (bridge) {
    window.__fushiBrowseBridge = bridge && typeof bridge === 'object' && Array.isArray(bridge.dicts)
        ? bridge : null;
    window.__fushiBrowseCandidates = {};
    window.__fushiDecorateBrowseBridges();
};

window.__fushiSetBrowseCandidates = function (candidates) {
    window.__fushiBrowseCandidates = candidates && typeof candidates === 'object' ? candidates : {};
    window.__fushiDecorateBrowseBridges();
};

function __fushiBrowseLabel(template, values) {
    return `${template || ''}`.replace(/\{(\w+)\}/g, (_, name) =>
        Object.prototype.hasOwnProperty.call(values, name) ? `${values[name]}` : '');
}

function __fushiBrowseOpen(event, dict, key) {
    if (event) {
        event.preventDefault();
        event.stopPropagation();
    }
    if (typeof window.flutter_inappwebview?.callHandler === 'function') {
        __fushiPopupBridge.callHandler('openInBrowse', dict, key);
    }
}

function __fushiBrowseCandidateKey(expression, dict) {
    return `${expression}\u0000${dict}`;
}

window.__fushiDecorateBrowseBridges = function () {
    const bridge = window.__fushiBrowseBridge;
    const container = __fushiContainer();
    if (!container) return 0;
    if (!bridge) {
        container.querySelectorAll('.fushi-browse-open, .fushi-browse-more').forEach((n) => n.remove());
        container.querySelectorAll('.fushi-browse-header').forEach((n) => n.classList.remove('fushi-browse-header'));
        return 0;
    }
    const dicts = new Set(bridge.dicts.map((d) => `${d}`));
    const labels = bridge.labels && typeof bridge.labels === 'object' ? bridge.labels : {};
    const names = bridge.displayNames && typeof bridge.displayNames === 'object'
        ? bridge.displayNames : {};
    const entries = Array.isArray(window.lookupEntries) ? window.lookupEntries : [];
    const domIndex = Array.isArray(window._entryDomIndex) ? window._entryDomIndex : [];
    const entryEls = Array.from(container.children || []).filter(
        (node) => node.classList && node.classList.contains('entry'));
    const candidates = window.__fushiBrowseCandidates || {};
    let decorated = 0;
    for (let i = 0; i < entries.length; i++) {
        const dom = domIndex[i];
        const entryEl = typeof dom === 'number' && dom >= 0 ? entryEls[dom] : null;
        const expression = entries[i] && entries[i].expression;
        if (!entryEl || !expression) continue;
        entryEl.querySelectorAll('details.glossary-group').forEach((group) => {
            const summary = group.querySelector('summary.dict-label');
            const wrapper = group.querySelector('[data-dictionary]');
            const dict = wrapper ? wrapper.getAttribute('data-dictionary') : '';
            if (!summary || !wrapper || !dict || !dicts.has(dict)) return;
            if (!summary.querySelector('.fushi-browse-open')) {
                const name = names[dict] || dict;
                const button = el('button', {
                    className: 'fushi-browse-open',
                    type: 'button',
                    title: __fushiBrowseLabel(labels.open, { name }),
                });
                button.setAttribute('data-dict', dict);
                button.setAttribute('aria-label', __fushiBrowseLabel(labels.open, { name }));
                button.appendChild(el('span', {
                    className: 'fushi-browse-open-long',
                    textContent: __fushiBrowseLabel(labels.open, { name }),
                }));
                button.appendChild(el('span', {
                    className: 'fushi-browse-open-short',
                    textContent: `${labels.openShort || ''}`,
                }));
                button.appendChild(el('span', { className: 'fushi-browse-arrow', textContent: '↗' }));
                button.addEventListener('mousedown', (e) => e.preventDefault());
                button.addEventListener('click', (e) => __fushiBrowseOpen(e, dict, expression));
                summary.appendChild(button);
                summary.classList.add('fushi-browse-header');
                decorated++;
            }
            const info = candidates[__fushiBrowseCandidateKey(expression, dict)];
            let existing = null;
            for (const child of Array.from(wrapper.children || [])) {
                if (child.classList && child.classList.contains('fushi-browse-more')) existing = child;
            }
            if (!info || !Array.isArray(info.rows) || (!info.rows.length && !info.more)) {
                if (existing) existing.remove();
                return;
            }
            if (existing && existing.getAttribute('data-for') === expression) return;
            if (existing) existing.remove();
            const more = el('div', { className: 'fushi-browse-more' });
            more.setAttribute('data-for', expression);
            more.appendChild(el('span', {
                className: 'fushi-browse-more-label',
                textContent: `${labels.alsoHere || ''}`,
            }));
            info.rows.forEach((row) => {
                const key = `${row}`;
                const chip = el('button', { className: 'fushi-browse-chip', type: 'button', textContent: key });
                chip.addEventListener('mousedown', (e) => e.preventDefault());
                chip.addEventListener('click', (e) => __fushiBrowseOpen(e, dict, key));
                more.appendChild(chip);
            });
            const total = Number(info.more) || 0;
            if (total > 0) {
                const chip = el('button', {
                    className: 'fushi-browse-chip fushi-browse-chip-more',
                    type: 'button',
                    textContent: __fushiBrowseLabel(labels.more, { count: total }),
                });
                chip.addEventListener('mousedown', (e) => e.preventDefault());
                chip.addEventListener('click', (e) => __fushiBrowseOpen(e, dict, expression));
                more.appendChild(chip);
            }
            wrapper.appendChild(more);
            decorated++;
        });
    }
    __fushiEnsureBrowseBridgeStyle();
    return decorated;
};

function __fushiEnsureBrowseBridgeStyle() {
    if (document.getElementById('fushi-browse-bridge-style')) return;
    const style = document.createElement('style');
    style.id = 'fushi-browse-bridge-style';
    // 标题行的宽度由词典名优先使用（反馈 talmDnUqLO）：多列时卡片只有视口的几分之一宽，
    // 按钮带着完整词典名又不收缩，词典名会被挤成一字一行。所以长短文案按标题行自己的宽度选
    // （容器是 summary），长文案放不下先省略按钮、不挤词典名；窄到连短文案都要抢词典名的
    // 宽度时只留 ↗（title / aria-label 仍是完整说明）。@media 那条只给不认容器查询的旧内核。
    style.textContent = `
summary.dict-label.fushi-browse-header { container-type: inline-size; }
summary.dict-label .fushi-browse-open {
    margin-inline-start: 8px; display: inline-flex; align-items: center; gap: 4px;
    box-sizing: border-box; flex: 0 1000 auto; min-width: 7em; max-width: calc(100% - 8px); overflow: hidden;
    height: 28px; padding: 0 12px; border: 0; border-radius: 14px; cursor: pointer;
    font-family: inherit; font-size: 12px; line-height: 1; white-space: nowrap;
    background: var(--md-sys-color-secondary-container, rgba(127,127,127,.18));
    color: var(--md-sys-color-on-secondary-container, inherit);
}
html.fushi-m3e summary.dict-label .fushi-browse-open { margin-inline-start: auto; }
summary.dict-label .fushi-browse-open-long { min-width: 0; overflow: hidden; text-overflow: ellipsis; line-height: 1.5; }
summary.dict-label .fushi-browse-open-short { display: none; }
summary.dict-label .fushi-browse-arrow { flex: none; }
@media (max-width: 480px) {
    summary.dict-label .fushi-browse-open { flex-shrink: 0; min-width: 0; }
    summary.dict-label .fushi-browse-open-long { display: none; }
    summary.dict-label .fushi-browse-open-short { display: inline; }
}
@container (max-width: 480px) {
    summary.dict-label .fushi-browse-open { flex-shrink: 0; min-width: 0; }
    summary.dict-label .fushi-browse-open-long { display: none; }
    summary.dict-label .fushi-browse-open-short { display: inline; }
}
@container (max-width: 240px) {
    summary.dict-label .fushi-browse-open { padding: 0 8px; }
    summary.dict-label .fushi-browse-open-short { display: none; }
}
.fushi-browse-more { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; margin: 10px 0 4px; }
.fushi-browse-more-label { opacity: .7; font-size: .85em; }
.fushi-browse-chip {
    height: 28px; padding: 0 10px; border-radius: 14px; cursor: pointer; font: inherit; font-size: .85em;
    border: 1px solid var(--md-sys-color-outline-variant, rgba(127,127,127,.4));
    background: transparent; color: inherit;
}
.fushi-browse-chip-more { color: var(--md-sys-color-primary, inherit); }
`;
    (document.head || document.documentElement).appendChild(style);
}
