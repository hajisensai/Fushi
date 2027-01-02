// ===== 词条头一行 + 「⋯」菜单（查词弹窗重设计第一批，A 排法）=====
// 弹窗只有一排按钮：词条头第一行 = [后退] 词头 读音 发音 … 常驻按钮 制卡 ⋯ 关闭。它自己就是顶栏，
// 吸在滚动区顶上（popup.css position:sticky），宿主不再另画一条。
//   · 每个词条的头都露出自己的整排按钮，按钮留在自己的 .entry 里，作用于哪个词条是结构保证的。
//     后退 / 关闭管的是整个弹窗，只画在正在看的那个词条（.is-active）上；别的词条不给关闭留空位，
//     按钮贴着右缘，滚到它时让出一格（.is-taking-over）。放得下什么仍按「有关闭」算，交接不改排布。
//   · 吸住时挂 .is-stuck：词头变小、读音跟在后面。第一行高度恒定（--fushi-head-height），第二行
//     （.entry-header-meta）是它下面的普通内容、随正文滚走，所以收缩不改布局高度、不会跳动。
//   · 按钮三档（常驻 / 更多 / 隐藏）由宿主注入的 window.__fushiHeaderButtons 定；「更多」与放不下的
//     常驻按钮留在 DOM 里停驻（.is-parked），从「⋯」的网格里点到的就是它们本身。用户也可以选
//     「放不下时换第二排」（window.popupHeaderOverflowWrap）：放不下的那几颗挪进词条头下面的
//     .head-overflow，它与第二行一样是普通内容，每个词条都画着，换到哪个词条高度都不变。
//   · 宿主动作（关闭、后退、收藏句子、重播……）由宿主经 fushiSetHostChrome 声明有什么、什么状态，
//     点了走 popupHostAction 桥；没有这根桥的表面（扩展、应用外查词窗、样式预览）一颗都不画。

const FUSHI_HEAD_DEFAULT_PINNED = ['favorite'];
// 固定显示、不分档的槽位。
const FUSHI_HEAD_FIXED_SLOTS = ['audio', 'mine'];
// 一行挤时词头先缩到这个字号（与吸住后同大），还放不下才把常驻按钮收走。
const FUSHI_HEADWORD_COMPACT_PX = 20;
// 吸住后词头旁边至少剩这么宽才露出读音（间距 + 两个 13px 假名）。
const FUSHI_HEAD_READING_MIN_PX = 34;
// 宿主没注入文案时的兜底（浏览器扩展由 i18n.js 装同名表）。
const FUSHI_HEAD_LABELS = {
    favorite: 'Favorite', srs: 'Review status', openAnki: 'Open in Anki', copySentence: 'Copy sentence',
    crossAppAudio: 'Adjust audio', sentenceEdit: 'Edit sentence', advanced: 'Advanced', toc: 'Contents',
    find: 'Find', more: 'More', close: 'Close', back: 'Back', forward: 'Forward', settings: 'Popup settings',
    font: 'Text size', fontDown: 'Smaller text', fontUp: 'Larger text',
    mineTo: 'Make this card in',
};

function __fushiHeadLabel(name) {
    const labels = window.__fushiHeaderLabels;
    const own = labels && typeof labels[name] === 'string' ? labels[name] : '';
    return own || FUSHI_HEAD_LABELS[name] || '';
}

function __fushiHeadTierOf(slot) {
    const config = window.__fushiHeaderButtons || {};
    if (Array.isArray(config.hidden) && config.hidden.includes(slot)) return 'hidden';
    if (FUSHI_HEAD_FIXED_SLOTS.includes(slot)) return 'pinned';
    const pinned = Array.isArray(config.pinned) ? config.pinned : FUSHI_HEAD_DEFAULT_PINNED;
    return pinned.includes(slot) ? 'pinned' : 'more';
}

// 按用户排的顺序；没提到的（宿主没注入 / 新加的按钮）按登记顺序跟在后面。
function __fushiHeadOrdered(slots) {
    const config = window.__fushiHeaderButtons;
    const order = config && Array.isArray(config.order) ? config.order : [];
    const rank = (slot) => { const i = order.indexOf(slot); return i < 0 ? order.length : i; };
    return slots.map((entry, i) => ({ entry, i }))
        .sort((a, b) => rank(a.entry.slot) - rank(b.entry.slot) || a.i - b.i)
        .map((x) => x.entry);
}

// ---------- 宿主声明的动作与状态 ----------
// {close, back, forward, settings: bool, actions: [{slot, icon, label, active, enabled}]}
function __fushiHostChromeState() {
    const state = window.__fushiHostChrome;
    return state && typeof state === 'object' && fushiHasBridge('popupHostAction') ? state : null;
}

window.fushiSetHostChrome = function (state) {
    window.__fushiHostChrome = state && typeof state === 'object' ? state : null;
    for (const header of __fushiEntryHeads()) __fushiArrangeEntryHead(header);
    if (__fushiMoreMenu) __fushiRenderMoreMenu();
};

function __fushiCallHostAction(action, anchor) {
    const rect = anchor && typeof anchor.getBoundingClientRect === 'function'
        ? anchor.getBoundingClientRect() : { left: 0, top: 0, width: 0, height: 0 };
    return __fushiPopupBridge.callHandler('popupHostAction',
        { action, x: rect.left, y: rect.top, width: rect.width, height: rect.height });
}

function __fushiHeadControl(name, icon, onclick) {
    const button = el('button', {
        className: 'inline-action-button head-control head-' + name, type: 'button',
        onclick: (e) => { if (e) e.stopPropagation(); onclick(button); },
    });
    setButtonIcon(button, icon);
    setInlineButtonTip(button, __fushiHeadLabel(name));
    return button;
}

function buildFindButton() {
    const button = el('button', {
        className: 'inline-action-button find-button', type: 'button',
        onclick: (e) => { if (e) e.stopPropagation(); window.fushiPopupOpenFind(); },
    });
    setButtonIcon(button, 'search');
    setInlineButtonTip(button, __fushiHeadLabel('find'));
    return button;
}

function __fushiHostActionNode(head, action) {
    let node = head.hostNodes.get(action.slot);
    if (!node) {
        node = el('button', {
            className: 'inline-action-button head-host-action', type: 'button',
            onclick: (e) => {
                if (e) e.stopPropagation();
                __fushiCallHostAction(action.slot, __fushiHeadAnchorOf(node));
            },
        });
        node.dataset.hostSlot = action.slot;
        head.hostNodes.set(action.slot, node);
    }
    if (node.dataset.icon !== action.icon) setButtonIcon(node, action.icon);
    const label = action.label || __fushiHeadLabel(action.slot);
    if (node.dataset.fushiTip !== label) setInlineButtonTip(node, label);
    node.disabled = action.enabled === false;
    node.classList.toggle('is-on', action.active === true);
    return node;
}

// ---------- 组装 ----------
function fushiAssembleEntryHead(header, parts) {
    const group = el('div', { className: 'header-buttons' });
    const head = {
        audio: parts.audio || null, slots: parts.slots, group, hostNodes: new Map(), signature: null,
        back: null, close: null, overflow: null, meta: null, metaInline: false, restWidth: 0, compact: 1,
        more: __fushiHeadControl('more', 'navMore', () => __fushiToggleMoreMenu(header)),
    };
    head.more.setAttribute('aria-haspopup', 'dialog');
    head.more.setAttribute('aria-expanded', 'false');
    header.__fushiHead = head;
    if (head.audio) {
        if (__fushiHeadTierOf('audio') === 'hidden') head.audio.classList.add('fushi-user-hidden');
        header.appendChild(head.audio);
    }
    header.appendChild(group);
    __fushiArrangeEntryHead(header);
}

// 把按钮按排布挂进按钮组。宿主状态变了也走这里：槽位没增减时只就地更新图标与可用态，不重挂 DOM
// （焦点、悬停提示不丢）。
function __fushiArrangeEntryHead(header) {
    const head = header && header.__fushiHead;
    if (!head) return;
    const chrome = __fushiHostChromeState();
    const syncControl = (name, wanted, icon, mount) => {
        if (wanted && !head[name]) {
            head[name] = __fushiHeadControl(name, icon, (b) => __fushiCallHostAction(name, b));
            mount(head[name]);
        } else if (!wanted && head[name]) {
            head[name].remove();
            head[name] = null;
        }
    };
    syncControl('back', !!(chrome && chrome.back), 'back', (b) => header.insertBefore(b, header.firstChild));
    const own = head.slots.filter((s) => s.slot !== 'mine');
    const mine = head.slots.find((s) => s.slot === 'mine');
    const host = (chrome && Array.isArray(chrome.actions) ? chrome.actions : [])
        .filter((a) => a && typeof a.slot === 'string' && !own.some((s) => s.slot === a.slot))
        .map((a) => ({ slot: a.slot, nodes: [__fushiHostActionNode(head, a)] }));
    // 前进只在能前进时出现，固定在「⋯」里。
    if (chrome && chrome.forward) {
        host.push({ slot: 'forward', tier: 'more', nodes: [__fushiHostActionNode(head, { slot: 'forward', icon: 'forward' })] });
    }
    const placed = __fushiHeadOrdered(own.concat(host))
        .map((s) => ({ slot: s.slot, nodes: s.nodes, tier: s.tier || __fushiHeadTierOf(s.slot) }));
    const signature = placed.map((s) => s.slot + ':' + s.tier).join('|') + '#' + !!(chrome && chrome.close);
    if (signature !== head.signature) {
        head.signature = signature;
        for (const child of Array.from(head.group.children)) head.group.removeChild(child);
        if (head.overflow) head.overflow.textContent = '';
        if (mine) placed.push({ slot: 'mine', nodes: mine.nodes, tier: __fushiHeadTierOf('mine') });
        for (const s of placed) {
            for (const node of s.nodes) {
                if (!node) continue;
                node.dataset.headSlot = s.slot;
                node.classList.toggle('fushi-user-hidden', s.tier === 'hidden');
                node.classList.toggle('is-in-more', s.tier === 'more');
                head.group.appendChild(node);
            }
        }
        head.group.appendChild(head.more);
        if (chrome && chrome.close) {
            head.close = head.close || __fushiHeadControl('close', 'close', (b) => __fushiCallHostAction('close', b));
            head.group.appendChild(head.close);
        } else {
            head.close = null;
        }
    }
    // 没有词头可挂的状态（只有汉字卡 / 词条全被过滤 / 空结果）：宿主给不出控件就整条不画。
    if (header.classList.contains('is-bare')) header.classList.toggle('is-empty', !chrome);
    __fushiScheduleHeadLayout(header);
}

// 没有词条头的结果（只有汉字卡、词条全被隐藏词典过滤、空结果）仍要能关、能返回。
function __fushiMountBareHead(container) {
    const header = el('div', { className: 'entry-header is-bare is-active' });
    fushiAssembleEntryHead(header, { audio: null, slots: [] });
    container.insertBefore(header, container.firstChild);
    __fushiLayoutEntryHeads([header]);
}

// 第一个真渲染出来的词条：它的头当场露出全部控件并同步排一次版，首帧就是最终样子。
function __fushiMountFirstEntryHead(entry) {
    const header = entry.firstElementChild;
    header.classList.add('is-active');
    __fushiLayoutEntryHeads([header]);
}

// 汉字卡住进第一个词条里（第二行之后、词典之前），词条头才始终在最上面。
function __fushiAdoptKanjiSection(entry, section) {
    if (!section) return;
    const glossary = Array.from(entry.children).find((c) => c.classList.contains('glossary-section'));
    entry.insertBefore(section, glossary || null);
}

function __fushiEntryHeads() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return [];
    return Array.from(container.querySelectorAll('.entry-header')).filter((h) => !!h.__fushiHead);
}

// 这颗按钮此刻有没有东西可点（已制卡才有的 ↗、录到声音才有的「调整音频」……）。
function __fushiHeadSlotAvailable(node) {
    if (!node || node.hidden || (node.style && node.style.display === 'none')) return false;
    const off = (n, ...names) => names.some((c) => n.classList.contains(c));
    if (off(node, 'fushi-user-hidden', 'open-anki-hidden', 'srs-status-hidden')) return false;
    if (off(node, 'open-anki-srs-owned')) {
        // 复习状态标记可见时由它接管 ↗，两颗去的是同一张笔记。
        const head = (__fushiHeaderOf(node) || {}).__fushiHead;
        const badge = head && __fushiHeadSlotNodes(head).find((n) => n.classList.contains('srs-status-badge'));
        if (badge && !off(badge, 'srs-status-hidden', 'fushi-user-hidden')) return false;
    }
    return true;
}

// 提示 / 面板 / 宿主菜单锚在哪：按钮停驻在「⋯」里时锚在「⋯」上。
function __fushiHeadAnchorOf(button) {
    const header = __fushiHeaderOf(button);
    const head = header && header.__fushiHead;
    if (!head || !(button.classList.contains('is-parked') || button.classList.contains('is-in-more'))) return button;
    return head.more;
}

// 节点所在词条的头：换到第二排的按钮、没并进第一行的第二行都不在 .entry-header 里面。
function __fushiHeaderOf(node) {
    if (!node || typeof node.closest !== 'function') return null;
    const own = node.closest('.entry-header');
    if (own) return own;
    const row = node.closest('.head-overflow, .entry-header-meta');
    return row ? row.__fushiHeader : null;
}

// 这一头的全部按钮（第一行里的 + 换到第二排的），按排布顺序。
function __fushiHeadSlotNodes(head) {
    return Array.from(head.group.children).concat(head.overflow ? Array.from(head.overflow.children) : [])
        .filter((n) => n.dataset.headSlot);
}

function __fushiHeadParkedNodes(head) {
    return Array.from(head.group.children).filter((n) => n.dataset.headSlot &&
        (n.classList.contains('is-in-more') || n.classList.contains('is-parked')) && __fushiHeadSlotAvailable(n));
}

// ---------- 一行放得下什么（常驻按钮 / 第二行并进第一行）----------
// 按「全部控件都露出」算，与此刻是不是 .is-active / .is-stuck 无关：滚动中不会改排布，也就不改高度。
var __fushiHeadObserver = null;
var __fushiHeadDirty = new Set();
var __fushiHeadRaf = 0;

function __fushiMeasureEntryHead(header) {
    const head = header.__fushiHead;
    if (!head || !header.isConnected) return null;
    const width = header.clientWidth;
    if (!width) return null;
    const px = (v) => parseFloat(v) || 0;
    const cs = getComputedStyle(header);
    const gap = px(cs.columnGap);
    const groupGap = px(getComputedStyle(head.group).columnGap);
    const row = width - px(cs.paddingLeft) - px(cs.paddingRight);
    const stuck = header.classList.contains('is-stuck');
    const headword = header.querySelector('.expression-scroll');
    if (headword && (!stuck || !head.restWidth)) {
        // 折回没缩过字号时的宽；缩过之后取整有零点几 px 的出入，差得不多就沿用旧值，免得来回重排。
        const rest = headword.scrollWidth / __fushiHeadwordScale(headword);
        if (!head.restWidth || Math.abs(rest - head.restWidth) > head.restWidth * 0.03) head.restWidth = rest;
        head.compact = Math.min(1, FUSHI_HEADWORD_COMPACT_PX / (__fushiHeadwordBaseSize(headword) || FUSHI_HEADWORD_COMPACT_PX));
    }
    const natural = headword ? head.restWidth : 0;
    const w = (node, g) => (node && node.parentNode && !node.classList.contains('fushi-user-hidden')
        ? node.offsetWidth + g : 0);
    const hasExtras = __fushiMoreMenuHasExtras();
    const optional = __fushiHeadSlotNodes(head).filter((n) => n.dataset.headSlot !== 'mine');
    const pinned = optional.filter((n) => !n.classList.contains('is-in-more') && __fushiHeadSlotAvailable(n));
    let more = hasExtras || optional.some((n) => n.classList.contains('is-in-more') && __fushiHeadSlotAvailable(n));
    const mine = Array.from(head.group.children).find((n) => n.dataset.headSlot === 'mine');
    // 按钮组与词头之间还有一道行间距；词头那一块自己的外边距也不归词头用。按钮各带一道组内间距
    // 来加，n 颗只有 n-1 道，多出的一道减掉。
    const main = header.querySelector('.entry-header-main');
    const mainStyle = main ? getComputedStyle(main) : null;
    const mainMargin = mainStyle ? px(mainStyle.marginLeft) + px(mainStyle.marginRight) : 0;
    const fixed = gap + mainMargin - groupGap + w(head.back, gap) + w(head.audio, gap) + w(mine, groupGap) + w(head.close, groupGap);
    const moreWidth = w(head.more, groupGap);
    const reserve = Math.min(natural * head.compact, Math.max(96, row * 0.42));
    const fits = (budget) => {
        const parked = [];
        let left = budget;
        for (const node of pinned) {
            const need = node.offsetWidth + groupGap;
            if (parked.length === 0 && need <= left) left -= need; else parked.push(node);
        }
        return { parked, left };
    };
    const wrap = window.popupHeaderOverflowWrap === true;
    let plan = fits(row - fixed - reserve - (more ? moreWidth : 0));
    if (!more && !wrap && plan.parked.length) {
        more = true;
        plan = fits(row - fixed - reserve - moreWidth);
    }
    let inline = head.metaInline;
    if (head.meta && !stuck) {
        const need = __fushiHeadMetaWidth(head.meta);
        inline = need > 0 && need + gap * 2 <= plan.left + reserve - natural;
    }
    // 词头放不下就缩字号（下限在 .expression 的样式里），到下限还放不下才横滚。
    const room = Math.max(0, plan.left + reserve);
    const raw = natural > room ? Math.floor((room / natural) * 50) / 50 : 1;
    // 上次按实际排版收过、算出来的又没变，就沿用收好的，不再试一遍。
    const settled = head.settled && head.settled.raw === raw && head.settled.natural === natural ? head.settled : null;
    const fit = settled ? settled.fit : raw;
    return { header, head, headword, parked: new Set(plan.parked), pinned: optional, wrap, more, inline, fit,
        raw, natural, settled, binding: natural * 1.03 > room, stuckFit: Math.min(1, fit / head.compact),
        tight: room - natural * Math.min(head.compact, fit) < FUSHI_HEAD_READING_MIN_PX };
}

// 放不下的常驻按钮挪进第二排 / 挪回第一行；第二排空了就摘掉。只搬位置变了的，焦点不丢。
function __fushiSyncHeadOverflow(header, head, wrapped) {
    if (wrapped.length && !head.overflow) {
        head.overflow = el('div', { className: 'header-buttons head-overflow' });
        head.overflow.__fushiHeader = header;
    }
    const row = head.overflow;
    if (!row) return;
    const mine = Array.from(head.group.children).find((n) => n.dataset.headSlot === 'mine') || head.more;
    for (const node of Array.from(row.children)) if (!wrapped.includes(node)) head.group.insertBefore(node, mine);
    wrapped.forEach((node, i) => { if (row.children[i] !== node) row.insertBefore(node, row.children[i] || null); });
    if (!wrapped.length) row.remove();
    else if (header.nextSibling !== row) header.parentNode.insertBefore(row, header.nextSibling);
}

function __fushiHeadwordBaseSize(headword) {
    return parseFloat(getComputedStyle(headword).getPropertyValue('--fushi-headword-size')) || 0;
}

// 词头此刻的字号相对它本来字号（--fushi-headword-size）的倍数。
function __fushiHeadwordScale(headword) {
    const expression = headword.querySelector('.expression');
    if (!expression) return 1;
    const base = __fushiHeadwordBaseSize(headword);
    const now = parseFloat(getComputedStyle(expression).fontSize);
    return base > 0 && now > 0 ? now / base : 1;
}

// 字宽不随字号严格等比（字形微调、取整），按比例算出的字号可能还宽出一两像素：词头占满这一行时按
// 实际排出来的宽再收，一次一档，直到放得下或到了样式里的字号下限。吸住时字号另有一份，不在这里量。
function __fushiSettleHeadwordFit({ header, head, headword, fit, raw, natural, settled, binding }) {
    if (!binding || (settled && settled.floor) || header.classList.contains('is-stuck')) return;
    const write = (value) => headword.style.setProperty('--fushi-headword-fit', String(value));
    let now = fit;
    let scale = __fushiHeadwordScale(headword);
    let floor = false;
    while (headword.scrollWidth > headword.clientWidth) {
        const next = (Math.round(now * 50) - 1) / 50;
        write(next);
        const smaller = __fushiHeadwordScale(headword);
        if (smaller >= scale) {
            write(now);
            floor = true;
            break;
        }
        now = next;
        scale = smaller;
    }
    head.settled = { raw, natural, fit: now, floor };
    if (now === fit) return;
    head.fit = now;
    head.stuckFit = Math.min(1, now / head.compact);
    headword.style.setProperty('--fushi-headword-stuck-fit', String(head.stuckFit));
}

// 右边还有没露出来的字时边缘淡出，提示可以横滚；滚到头就不淡。
function __fushiMarkHeadwordClip(headword) {
    headword.classList.toggle('is-clipped',
        headword.scrollWidth - headword.clientWidth - Math.abs(headword.scrollLeft) > 1);
}

// 第二行排成一行的固有宽（只读），与它此刻在哪、折没折行无关。
function __fushiHeadMetaWidth(meta) {
    const gap = parseFloat(getComputedStyle(meta).columnGap) || 0;
    let sum = 0;
    let count = 0;
    for (const child of Array.from(meta.children || [])) {
        const w = metaSectionRowWidth(child);
        if (w <= 0) continue;
        sum += w;
        count++;
    }
    return count ? Math.ceil(sum + gap * (count - 1)) : 0;
}

// 先全部量、再统一写（一次回流）。写发生在 ResizeObserver 投递之外（BUG-4106）。
function __fushiLayoutEntryHeads(headers) {
    const plans = [];
    headers.forEach((header) => { const p = __fushiMeasureEntryHead(header); if (p) plans.push(p); });
    for (const { header, head, headword, parked, pinned, wrap, more, inline, fit, stuckFit, tight } of plans) {
        header.classList.toggle('is-tight', tight);
        if (headword && fit !== (head.fit || 1)) {
            head.fit = fit;
            headword.style.setProperty('--fushi-headword-fit', String(fit));
        }
        if (headword && stuckFit !== head.stuckFit) {
            head.stuckFit = stuckFit;
            headword.style.setProperty('--fushi-headword-stuck-fit', String(stuckFit));
        }
        for (const node of pinned) node.classList.toggle('is-parked', !wrap && parked.has(node));
        head.more.classList.toggle('is-unavailable', !more);
        if (head.meta && inline !== head.metaInline) {
            head.metaInline = inline;
            head.meta.classList.toggle('is-inline', inline);
            if (inline) header.insertBefore(head.meta, head.group);
            else header.parentNode.insertBefore(head.meta, header.nextSibling);
        }
        __fushiSyncHeadOverflow(header, head, wrap ? pinned.filter((node) => parked.has(node)) : []);
    }
    for (const plan of plans) {
        if (!plan.headword) continue;
        __fushiSettleHeadwordFit(plan);
        __fushiMarkHeadwordClip(plan.headword);
    }
}

function __fushiScheduleHeadLayout(node) {
    const header = __fushiHeaderOf(node);
    if (!header || typeof requestAnimationFrame !== 'function') return;
    __fushiHeadDirty.add(header);
    if (__fushiHeadRaf) return;
    __fushiHeadRaf = requestAnimationFrame(() => {
        __fushiHeadRaf = 0;
        const headers = __fushiHeadDirty;
        __fushiHeadDirty = new Set();
        __fushiLayoutEntryHeads(headers);
    });
}

function __fushiObserveEntryHead(header) {
    if (!header.__fushiHead || typeof ResizeObserver !== 'function') return;
    if (!__fushiHeadObserver) {
        __fushiHeadObserver = new ResizeObserver((records) => {
            records.forEach((record) => __fushiScheduleHeadLayout(record.target));
        });
    }
    __fushiHeadObserver.observe(header);
    const headword = header.querySelector('.expression-scroll');
    if (headword) headword.addEventListener('scroll', () => __fushiMarkHeadwordClip(headword), { passive: true });
    // 词头字体晚到会改它的宽度而不改这一行的宽。
    const expression = header.querySelector('.expression');
    if (expression) __fushiHeadObserver.observe(expression);
    // 第二行的内容会就地变（词频平均值 ⇄ 各本、音调来源名单展开）：要的宽变了就重算它还放不放得进
    // 第一行。量的是各分区而不是整行——整行在第二行时占满宽，内容变窄了它自己的尺寸不变。
    const meta = header.__fushiHead.meta;
    if (meta) for (const section of Array.from(meta.children)) __fushiHeadObserver.observe(section);
}

function __fushiResetEntryHeads() {
    if (__fushiHeadObserver) {
        try { __fushiHeadObserver.disconnect(); } catch (_) { /* no-op */ }
    }
    __fushiHeadDirty.clear();
    __fushiHeadNavNode = null;
    __fushiCloseMoreMenu(true);
    __fushiMoreSentence = null;
}

// ---------- 正在看哪个词条 ----------
// 粘顶线（不含词条头自己）：滚动容器可见区顶边，搜索条开着时再让到它下面。
function __fushiHeadLine() {
    const scroller = __fushiPopupScroller();
    const top = __fushiIsDocScroller(scroller) ? 0 : __fushiClientRect(scroller).top;
    return top + __fushiTopBarsHeight() * __fushiPopupContentZoom();
}

// 吸顶词条头占的高（屏幕坐标）；没有词条头（整条阅读）时是 0。
function __fushiHeadHeight() {
    const container = __fushiContainer();
    const header = container && typeof container.querySelector === 'function'
        ? container.querySelector('.entry-header.is-active') : null;
    return header && typeof header.getBoundingClientRect === 'function'
        ? __fushiClientRect(header).height || 0 : 0;
}

// 最后一个「头已经顶到第一行位置」的词条就是正在看的。后一个词条的头一碰到第一行就接手，所以
// 屏上总有一整排完整的按钮（含关闭），不会在两个词条交接时半截出屏。
function __fushiUpdateEntryHeads() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    const entries = Array.from(container.querySelectorAll(':scope > .entry'))
        .filter((e) => e.firstElementChild && e.firstElementChild.__fushiHead);
    if (!entries.length) return;
    const line = __fushiHeadLine();
    const reach = line + __fushiHeadHeight() - 1;
    let active = 0;
    const stuck = [];
    for (let i = 0; i < entries.length; i++) {
        const rect = __fushiClientRect(entries[i]);
        if (i > 0 && rect.top <= reach) active = i;
        stuck.push(rect.top < line - 1 && rect.bottom > line);
        if (rect.top > reach) { stuck.length = i + 1; break; }
    }
    entries.forEach((entry, i) => {
        const header = entry.firstElementChild;
        const wasStuck = header.classList.contains('is-stuck');
        const on = i === active;
        if (header.classList.contains('is-active') !== on) {
            header.classList.toggle('is-active', on);
            header.classList.toggle('is-taking-over', on && !!header.__fushiHead.close);
            if (!on && __fushiMoreMenu && __fushiMoreMenu.header === header) __fushiCloseMoreMenu();
        }
        if (wasStuck !== (stuck[i] === true)) {
            header.classList.toggle('is-stuck', stuck[i] === true);
            if (wasStuck) __fushiScheduleHeadLayout(header);
        }
    });
    __fushiFollowMoreMenu();
}

// ---------- 「⋯」菜单 ----------
var __fushiMoreMenu = null; // { menu, header, onDocPointerDown, anchorTop }
var __fushiMoreSentence = null; // { text, promise }：本次查词所在的句子

// 本次查词所在的句子：宿主直接给的 / 源文本条 / 问宿主。拿不到是空串。目录的「和原句有关」同一个来源。
function __fushiFetchLookupSentence() {
    if (typeof window.__fushiLookupSentence === 'string' && window.__fushiLookupSentence) {
        return Promise.resolve(window.__fushiLookupSentence);
    }
    const strip = window.__fushiSourceStrip;
    if (strip && Array.isArray(strip.chars) && strip.chars.length) return Promise.resolve(strip.chars.join(''));
    if (window.__fushiLookupSentenceHost === true && fushiHasBridge('lookupSentence')) {
        return Promise.resolve(__fushiPopupBridge.callHandler('lookupSentence'))
            .then((text) => (typeof text === 'string' ? text : ''), () => '');
    }
    return Promise.resolve('');
}

function __fushiPrimeMoreSentence() {
    if (__fushiMoreSentence) return __fushiMoreSentence;
    const state = { text: '', promise: null };
    __fushiMoreSentence = state;
    state.promise = __fushiFetchLookupSentence().then((text) => {
        state.text = String(text || '').trim();
        if (state.text && __fushiMoreSentence === state && __fushiMoreMenu) __fushiRenderMoreMenu();
    });
    return state;
}

function __fushiMoreHasContext() {
    return window.sentenceDraftEnabled && fushiHasBridge('setSentenceContext') && fushiHasBridge('mineEntry') &&
        window.__fushiMiningEnabled !== false && __fushiHeadTierOf('context') !== 'hidden';
}

// 字号步进：app 内就地改 zoom（与 Ctrl+滚轮同一个入口），应用外查词窗交给宿主改设置重渲。
function __fushiMoreFontStep() {
    if (typeof window.__fushiPopupZoomStep === 'function' && fushiHasBridge('popupZoomFont')) {
        return (dir) => window.__fushiPopupZoomStep(dir);
    }
    if (fushiHasBridge('popupZoomFontStep')) {
        return (dir) => __fushiPopupBridge.callHandler('popupZoomFontStep', dir);
    }
    return null;
}

function __fushiMoreMenuHasExtras() {
    const chrome = __fushiHostChromeState();
    return !!(__fushiMoreHasContext() || __fushiMoreFontStep() || (chrome && chrome.settings) ||
        __fushiSettingsHostKind() === 'embed');
}

function __fushiToggleMoreMenu(header) {
    if (__fushiMoreMenu && __fushiMoreMenu.header === header) __fushiCloseMoreMenu();
    else __fushiOpenMoreMenu(header);
}

function __fushiMoreQuote(header) {
    const text = __fushiPrimeMoreSentence().text;
    if (!text) return null;
    const quote = el('div', { className: 'fushi-more-quote' });
    if (window.__fushiLookupLanguage) quote.setAttribute('lang', window.__fushiLookupLanguage);
    const entryDiv = header.closest('.entry');
    const entry = entryDiv && window.lookupEntries
        ? window.lookupEntries[Number(entryDiv.dataset.fushiEntryIdx)] : null;
    const word = entry ? [entry.matched, entry.expression].find((w) => w && text.includes(w)) : '';
    const at = word ? text.indexOf(word) : -1;
    if (at < 0) {
        quote.textContent = text;
    } else {
        quote.append(text.slice(0, at), el('mark', { textContent: word }), text.slice(at + word.length));
    }
    return quote;
}

function __fushiMoreFontStepper(step) {
    const row = el('div', { className: 'context-row fushi-more-font' });
    row.appendChild(uiText(el('span', { className: 'context-label', textContent: __fushiHeadLabel('font') })));
    const value = el('span', { className: 'context-count' });
    const show = () => {
        const size = Number(window.__fushiPopupFontSize);
        value.textContent = size > 0 ? String(Math.round(size)) : '';
    };
    const button = (dir, icon, name) => {
        const b = el('button', {
            className: 'inline-action-button context-stepper-btn', type: 'button',
            onclick: () => { step(dir); show(); __fushiPlaceMoreMenu(); },
        });
        setButtonIcon(b, icon);
        b.setAttribute('aria-label', __fushiHeadLabel(name));
        return b;
    };
    show();
    row.append(button(-1, 'remove', 'fontDown'), value, button(1, 'add', 'fontUp'));
    return row;
}

function __fushiMoreClearButton() {
    const button = el('button', {
        className: 'inline-action-button clear-draft-button', type: 'button',
        onclick: async () => {
            if (button.dataset.busy === '1') return;
            button.dataset.busy = '1';
            button.disabled = true;
            try {
                await clearSentenceDraftOnHost();
            } finally {
                button.dataset.busy = '';
                button.disabled = false;
            }
        },
    });
    setButtonIcon(button, 'close');
    refreshClearDraftButton(button);
    return button;
}

function __fushiMoreTile(node) {
    const slot = node.dataset.headSlot;
    const scheme = node.dataset.mineSchemeLabel;
    const label = scheme !== undefined ? scheme
        : (node.dataset.hostSlot ? node.dataset.fushiTip : '') || __fushiHeadLabel(slot) || node.dataset.fushiTip || '';
    const tile = el('button', {
        className: 'fushi-more-tile', type: 'button',
        // 点网格 = 点那颗按钮本身：选区快照、单飞、状态全在它自己的处理器里。
        onpointerdown: () => { snapshotSelection(); },
        onclick: () => { __fushiCloseMoreMenu(); node.click(); },
    });
    const glyph = node.dataset.icon || { mined: 'mined', latest: 'mined' }[node.dataset.mineGlyph] || 'add';
    const icon = el('span', { className: 'fushi-more-icon' });
    icon.innerHTML = iconSvg(glyph);
    const text = el('span', { className: 'fushi-more-label', textContent: label });
    tile.append(icon, scheme !== undefined ? text : uiText(text));
    tile.dataset.headSlot = slot;
    tile.disabled = node.disabled === true || node.classList.contains('audio-unavailable');
    tile.classList.toggle('is-on', ['favorited', 'is-on', 'duplicate', 'latest'].some((c) => node.classList.contains(c)));
    return tile;
}

// 从上到下：原句 → 前后文加减句 + 字号 → 按钮网格 → 弹窗设置。没有分组标题。
function __fushiRenderMoreMenu() {
    const state = __fushiMoreMenu;
    if (!state) return;
    const { menu, header } = state;
    const active = menu.contains(__fushiActiveElementIn(menu)) ? __fushiMoreItems(menu).indexOf(__fushiActiveElementIn(menu)) : -1;
    menu.textContent = '';
    const quote = __fushiMoreQuote(header);
    if (quote) menu.appendChild(quote);
    const step = __fushiMoreFontStep();
    const context = __fushiMoreHasContext();
    if (context || step) {
        const adjust = el('div', { className: 'fushi-more-adjust' });
        if (context) {
            const picker = buildSentenceContextPicker();
            refreshSentenceContextPicker(picker);
            adjust.appendChild(picker);
            if (fushiHasBridge('clearSentenceDraft')) adjust.appendChild(__fushiMoreClearButton());
        }
        if (step) adjust.appendChild(__fushiMoreFontStepper(step));
        menu.appendChild(adjust);
    }
    const parked = __fushiHeadParkedNodes(header.__fushiHead);
    if (parked.length) {
        const grid = el('div', { className: 'fushi-more-grid' });
        for (const node of parked) grid.appendChild(__fushiMoreTile(node));
        menu.appendChild(grid);
    }
    const chrome = __fushiHostChromeState();
    const embed = __fushiSettingsHostKind() === 'embed';
    if (embed || (chrome && chrome.settings)) {
        const settings = el('button', {
            className: 'fushi-more-settings', type: 'button',
            onclick: () => {
                __fushiCloseMoreMenu();
                const more = header.__fushiHead.more;
                if (embed) __fushiOpenSettings(more); else __fushiCallHostAction('settings', more);
            },
        });
        const chevron = el('span', { className: 'fushi-more-chevron' });
        chevron.innerHTML = iconSvg('forward');
        settings.append(uiText(el('span', { textContent: __fushiHeadLabel('settings') })), chevron);
        menu.appendChild(settings);
    }
    __fushiPlaceMoreMenu();
    if (active >= 0) __fushiFocusMoreItem(menu, __fushiMoreItems(menu)[active]);
}

function __fushiPlaceMoreMenu() {
    if (__fushiMoreMenu) __fushiTocPositionMenu(__fushiMoreMenu.menu, __fushiMoreMenu.header.__fushiHead.more, 320);
}

// 没吸顶的词条头会随正文滚动：菜单跟着自己的「⋯」走，「⋯」滚出可见区就收起。
function __fushiFollowMoreMenu() {
    const state = __fushiMoreMenu;
    if (!state) return;
    const rect = state.header.__fushiHead.more.getBoundingClientRect();
    if (Math.abs(rect.top - state.anchorTop) < 1) return;
    const scroller = __fushiPopupScroller();
    const bottom = __fushiIsDocScroller(scroller) ? window.innerHeight : scroller.getBoundingClientRect().bottom;
    if (rect.bottom <= __fushiHeadLine() || rect.top >= bottom) {
        __fushiCloseMoreMenu();
        return;
    }
    state.anchorTop = rect.top;
    __fushiPlaceMoreMenu();
}

function __fushiOpenMoreMenu(header) {
    const head = header.__fushiHead;
    __fushiCloseMoreMenu(true);
    __fushiTocCloseMenu();
    if (typeof closeAudioSourceMenu === 'function') closeAudioSourceMenu(false);
    __fushiHideButtonTip({ pinned: true });
    __fushiPrimeMoreSentence();
    const menu = el('div', { className: 'fushi-more-menu' });
    menu.setAttribute('role', 'dialog');
    menu.setAttribute('aria-label', __fushiHeadLabel('more'));
    applyAudioMenuTheme(menu);
    __fushiTocSkinOf(menu);
    menu.addEventListener('click', (e) => e.stopPropagation());
    menu.addEventListener('contextmenu', (e) => { e.preventDefault(); e.stopPropagation(); });
    menu.addEventListener('keydown', __fushiMoreMenuKeyDown);
    __fushiAudioMenuMount().appendChild(menu);
    const onDocPointerDown = (e) => {
        const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
        if (path.includes(menu) || path.includes(head.more)) return;
        __fushiCloseMoreMenu();
    };
    document.addEventListener('pointerdown', onDocPointerDown, true);
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    head.more.setAttribute('aria-expanded', 'true');
    window.addEventListener('resize', __fushiPlaceMoreMenu);
    __fushiMoreMenu = { menu, header, onDocPointerDown, anchorTop: head.more.getBoundingClientRect().top };
    __fushiRenderMoreMenu();
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => menu.classList.add('visible'));
    else menu.classList.add('visible');
    __fushiFocusMoreItem(menu, __fushiMoreItems(menu)[0]);
}

function __fushiCloseMoreMenu(instant) {
    const state = __fushiMoreMenu;
    if (!state) return;
    __fushiMoreMenu = null;
    __fushiReserveMenuRoom(0);
    window.removeEventListener('resize', __fushiPlaceMoreMenu);
    const { menu, header } = state;
    const hadFocus = menu.contains(__fushiActiveElementIn(menu));
    document.removeEventListener('pointerdown', state.onDocPointerDown, true);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    const more = header.__fushiHead.more;
    more.setAttribute('aria-expanded', 'false');
    menu.classList.remove('visible');
    const drop = () => { if (menu.parentNode) menu.parentNode.removeChild(menu); };
    if (instant || menu.classList.contains('no-motion')) drop(); else setTimeout(drop, 180);
    if (!instant && hadFocus && more.isConnected) {
        try { more.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
        __fushiHideButtonTip({ pinned: true });
    }
    if (__fushiHeadNavNode) __fushiMarkHeadNav(more);
}

function __fushiActiveElementIn(node) {
    const root = node && typeof node.getRootNode === 'function' ? node.getRootNode() : document;
    return (root && root.activeElement) || null;
}

function __fushiMoreItems(menu) {
    return Array.from(menu.querySelectorAll('button')).filter((b) => !b.disabled && !b.hidden);
}

function __fushiFocusMoreItem(menu, item) {
    if (!item) return;
    try { item.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    const box = menu.getBoundingClientRect();
    const rect = item.getBoundingClientRect();
    const scale = menu.offsetHeight ? box.height / menu.offsetHeight : 1;
    if (rect.top < box.top + 8) menu.scrollTop -= (box.top + 8 - rect.top) / scale;
    else if (rect.bottom > box.bottom - 8) menu.scrollTop += (rect.bottom - box.bottom + 8) / scale;
    if (__fushiHeadNavNode) __fushiMarkHeadNav(item);
}

// 网格里按方位走：该方向上最近的一颗。
function __fushiMoreNeighbor(menu, from, dir) {
    const items = __fushiMoreItems(menu);
    if (!from || !items.includes(from)) return items[0] || null;
    const a = from.getBoundingClientRect();
    const [ax, ay] = [a.left + a.width / 2, a.top + a.height / 2];
    let best = null;
    let score = Infinity;
    for (const item of items) {
        if (item === from) continue;
        const r = item.getBoundingClientRect();
        const dx = r.left + r.width / 2 - ax;
        const dy = r.top + r.height / 2 - ay;
        const main = { left: -dx, right: dx, up: -dy, down: dy }[dir];
        const cross = Math.abs(dir === 'left' || dir === 'right' ? dy : dx);
        const reach = dir === 'left' || dir === 'right' ? r.height / 2 : 0;
        if (main <= 4 || (reach && cross > reach)) continue;
        const s = main * 3 + cross;
        if (s < score) { score = s; best = item; }
    }
    return best;
}

function __fushiMoreMenuKeyDown(e) {
    const state = __fushiMoreMenu;
    if (!state) return;
    const dir = { ArrowLeft: 'left', ArrowRight: 'right', ArrowUp: 'up', ArrowDown: 'down' }[e.key];
    if (dir) {
        __fushiFocusMoreItem(state.menu, __fushiMoreNeighbor(state.menu, __fushiActiveElementIn(state.menu), dir));
    } else if (e.key === 'Escape' || e.key === 'Esc') {
        __fushiCloseMoreMenu();
    } else if (e.key === 'Enter' || e.key === ' ') {
        // 回车 / 空格是按钮自己的激活；只拦住弹窗的快捷键表。
        e.stopPropagation();
        return;
    } else {
        return;
    }
    e.preventDefault();
    e.stopPropagation();
}

// ---------- 宿主驱动的焦点（手柄 / 键盘光标从正文向上走到这一行）----------
// 键盘焦点在宿主那一侧，WebView 的 :focus-visible 不一定画，所以单独挂 .is-nav-focus。
var __fushiHeadNavNode = null;

function __fushiMarkHeadNav(node) {
    if (__fushiHeadNavNode && __fushiHeadNavNode.classList) __fushiHeadNavNode.classList.remove('is-nav-focus');
    __fushiHeadNavNode = node || null;
    if (node) node.classList.add('is-nav-focus');
}

function __fushiHeadNavItems() {
    const container = __fushiContainer();
    const header = container && container.querySelector('.entry-header.is-active');
    if (!header || !header.__fushiHead) return [];
    const overflow = header.__fushiHead.overflow;
    return Array.from(header.querySelectorAll('button')).concat(overflow && overflow.isConnected
        ? Array.from(overflow.querySelectorAll('button')) : []).filter((b) => !b.disabled &&
        (b.classList.contains('head-control') || __fushiHeadSlotAvailable(b)) &&
        !b.classList.contains('is-in-more') && !b.classList.contains('is-parked') &&
        !b.classList.contains('is-unavailable') && !b.closest('.entry-header-meta'));
}

// 返回 'head'（焦点仍在这一行或菜单里）/ 'content'（该回正文）/ 'blocked'（没有可停的按钮）。
window.fushiPopupHeadNav = function (command) {
    const menu = __fushiMoreMenu && __fushiMoreMenu.menu;
    if (command === 'exit') {
        __fushiCloseMoreMenu();
        __fushiMarkHeadNav(null);
        return 'content';
    }
    if (command === 'enter') {
        const items = __fushiHeadNavItems();
        const mine = items.find((b) => b.dataset.headSlot === 'mine');
        if (!items.length) return 'blocked';
        __fushiMarkHeadNav(mine || items[0]);
        return 'head';
    }
    if (menu) {
        if (command === 'back') { __fushiCloseMoreMenu(); return 'head'; }
        const at = menu.contains(__fushiHeadNavNode) ? __fushiHeadNavNode : null;
        if (command === 'activate') {
            if (at) at.click();
            return 'head';
        }
        const next = __fushiMoreNeighbor(menu, at, command);
        if (next) { __fushiHeadNavNode = __fushiHeadNavNode || next; __fushiFocusMoreItem(menu, next); }
        else if (command === 'up') __fushiCloseMoreMenu();
        return 'head';
    }
    if (command === 'down' || command === 'back') {
        __fushiMarkHeadNav(null);
        return 'content';
    }
    const items = __fushiHeadNavItems();
    if (!items.length) return 'blocked';
    const index = Math.max(0, items.indexOf(__fushiHeadNavNode));
    if (command === 'activate') {
        items[index].click();
        if (__fushiMoreMenu) __fushiMarkHeadNav(__fushiMoreItems(__fushiMoreMenu.menu)[0]);
        return 'head';
    }
    if (command === 'left' || command === 'right') {
        __fushiMarkHeadNav(items[Math.max(0, Math.min(items.length - 1, index + (command === 'right' ? 1 : -1)))]);
    }
    return 'head';
};

// 测试取菜单节点（扩展里它挂在独立的 shadow 宿主，页面查不到）。
window.__fushiEntryHeadDebug = { menu: () => (__fushiMoreMenu ? __fushiMoreMenu.menu : null), layout: () => __fushiLayoutEntryHeads(__fushiEntryHeads()) };
