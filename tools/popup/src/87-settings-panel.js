// ===== 弹窗里的「弹窗设置」面板（查词弹窗重设计第二批）=====
// 应用外查词窗和浏览器扩展画不到窗口外面，面板就在弹窗里整页打开；应用内弹窗的面板由 Flutter 画，
// 这里只剩写值的出口（拖侧边把手存位置）。
//
// 每一行是什么控件、叫什么、能选什么、现在是多少，全由宿主从设置页那一份读出来给（popupSettings
// 桥，契约见 lookup_popup_settings_port.dart），这里不认识任何一项设置，也不另存。写完宿主回一份
// 新的面板，弹窗按新设置重画。
//
// 面板开着时词条仍在底下（藏起来、不销毁）：关掉就回到原来的词、原来的滚动位置。
// { node, data, page, scrollTop, anchor, pending, holds, reply, refused }：
//   data    画着的面板。控件一动就先改这里，连着点第二下从新值算起；
//   pending 还没回来的写入；holds 正按着的滑杆 / 正拖着的按钮和圆点。两样都没有了才按宿主最后
//           一次的回包整块重画——中途重画会退回旧值，或者把手底下的控件换掉。
var __fushiSettings = null;
var __fushiSettingsWrites = Promise.resolve();

// 'embed' = 面板由这里画；'app' = 只接写值；其它 = 这个宿主改不了设置。
function __fushiSettingsHostKind() {
    return fushiHasBridge('popupSettings') ? window.__fushiPopupSettingsHost || '' : '';
}

// 在这个节点上起手的拖动归它自己：不传给「顶部下拉 / 横滑关弹窗」（popup_swipe_close_script.dart 在
// window 上听）。
function __fushiOwnDrags(node) {
    for (const type of ['pointerdown', 'touchstart']) {
        node.addEventListener(type, (e) => e.stopPropagation(), { passive: true });
    }
}

function __fushiSettingsIsOpen() {
    return !!__fushiSettings;
}

// 预览要的「屏幕」：扩展是网页视口，应用外查词窗是显示器工作区（弹窗自己的视口只有弹窗那么大）。
function __fushiSettingsScreen() {
    const embeddedInPage = !!window.__fushiRoot;
    const s = window.screen || {};
    return embeddedInPage
        ? { width: window.innerWidth, height: window.innerHeight }
        : { width: s.availWidth || window.innerWidth, height: s.availHeight || window.innerHeight };
}

function __fushiAskSettings(request) {
    // scale：扩展弹窗整个按 CSS zoom 放大，偏好里的一个像素画出来是 scale 个；应用外查词窗的比例
    // 宿主自己知道。
    return Promise.resolve(__fushiPopupBridge.callHandler('popupSettings',
        Object.assign({ screen: __fushiSettingsScreen() },
            window.__fushiRoot ? { scale: __fushiPopupContentZoom() } : null, request)));
}

// 改一项。按先后顺序写，回来的面板总是最后一次写入之后的样子。
function __fushiWritePopupSetting(id, value) {
    const state = __fushiSettings;
    if (state) state.pending++;
    __fushiSettingsWrites = __fushiSettingsWrites
        .then(() => __fushiAskSettings({ op: 'write', id, value }))
        .catch((e) => {
            window.__fushiReportCaughtError('popupSettings', e);
            return null;
        })
        .then((reply) => {
            if (!state || __fushiSettings !== state) return undefined;
            state.pending--;
            if (reply && reply.pages) state.reply = reply;
            else state.refused = true;
            return __fushiSettleSettings();
        });
    return __fushiSettingsWrites;
}

// 写入都回来了、手也松开了：按宿主最后说的样子重画。有写不进去的（宿主回 null）先重读一份，
// 控件回到真正生效的值。
async function __fushiSettleSettings() {
    const state = __fushiSettings;
    const idle = () => __fushiSettings === state && !state.pending && !state.holds;
    if (!state || !idle() || !(state.reply || state.refused)) return;
    if (state.refused) {
        state.refused = false;
        const fresh = await __fushiAskSettings({ op: 'read' }).catch((e) => {
            window.__fushiReportCaughtError('popupSettings', e);
            return null;
        });
        if (fresh && fresh.pages) state.reply = fresh;
        if (!idle() || !state.reply) return;
    }
    state.data = state.reply;
    state.reply = null;
    __fushiRenderSettings();
}

// 手按在控件上的这段时间不重画；返回松手。
function __fushiHoldSettings() {
    const state = __fushiSettings;
    let held = true;
    state.holds++;
    return () => {
        if (!held) return;
        held = false;
        state.holds--;
        void __fushiSettleSettings();
    };
}

// 宿主改过设置之后调（三个宿主同一条路）：[contentChanged] = 词条本身要换样子（按钮、折叠、词频……），
// 当前查词原样重画；否则只重排列数和跳转按钮。
window.fushiSettingsChanged = function (contentChanged) {
    if (!contentChanged) {
        window.fushiRelayoutDictionaries();
        __fushiNavUpdate();
    } else {
        __fushiRerenderKeepingView();
    }
    // 缩小图照弹窗此刻的列数、跳转条画；还有写入没回来的由 __fushiSettleSettings 一起画。
    if (__fushiSettings && !__fushiSettings.pending && !__fushiSettings.holds) __fushiRenderSettings();
};

// ---------- 开关 ----------
async function __fushiOpenSettings(anchor) {
    if (__fushiSettings) return;
    let data = null;
    try {
        data = await __fushiAskSettings({ op: 'read' });
    } catch (e) {
        window.__fushiReportCaughtError('popupSettings', e);
    }
    const container = __fushiContainer();
    if (__fushiSettings || !data || !Array.isArray(data.pages) || !container) return;
    const node = el('div', { className: 'fushi-settings' });
    node.setAttribute('role', 'dialog');
    node.setAttribute('aria-label', data.title);
    applyAudioMenuTheme(node);
    __fushiTocSkinOf(node);
    node.addEventListener('click', (e) => e.stopPropagation());
    __fushiOwnDrags(node);
    node.addEventListener('keydown', (e) => {
        if (e.key !== 'Escape') return;
        e.preventDefault();
        e.stopPropagation();
        __fushiCloseSettings();
    });
    const scroller = __fushiPopupScroller();
    __fushiSettings = { node, data, page: 'buttons',
        scrollTop: window.__fushiPendingScrollTop || scroller.scrollTop, anchor,
        pending: 0, holds: 0, reply: null, refused: false };
    window.__fushiPendingScrollTop = 0;
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    container.parentNode.insertBefore(node, container);
    container.classList.add('fushi-settings-open');
    __fushiRenderSettings();
    scroller.scrollTop = 0;
    __fushiNavUpdate();
    const first = node.querySelector('button');
    if (first) first.focus({ preventScroll: true });
}

function __fushiCloseSettings() {
    const state = __fushiSettings;
    if (!state) return;
    __fushiSettings = null;
    __fushiTocCloseMenu();
    __fushiReserveMenuRoom(0);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    if (state.node.parentNode) state.node.parentNode.removeChild(state.node);
    const container = __fushiContainer();
    if (container) container.classList.remove('fushi-settings-open');
    window.fushiRelayoutDictionaries();
    __fushiNavUpdate();
    __fushiSettleEntryHeads();
    __fushiPopupScroller().scrollTop = state.scrollTop;
    // 改完设置的词条还没全画出来，此刻可能不够高：画够了再回到这里。
    if (window._renderInProgress) window.__fushiPendingScrollTop = state.scrollTop;
    if (state.anchor && state.anchor.isConnected) {
        try { state.anchor.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
        __fushiHideButtonTip({ pinned: true });
    }
}
window.__fushiCloseSettings = __fushiCloseSettings;

// ---------- 画面板 ----------
function __fushiSettingsText(tag, className, text) {
    return uiText(el(tag, { className, textContent: text || '' }));
}

function __fushiSettingsIconButton(icon, label, onclick) {
    const button = el('button', { className: 'inline-action-button', type: 'button', onclick });
    setButtonIcon(button, icon);
    button.setAttribute('aria-label', label);
    return button;
}

function __fushiRenderSettings() {
    const { node, data } = __fushiSettings;
    const page = data.pages.find((p) => p.id === __fushiSettings.page) || data.pages[0];
    const active = __fushiActiveElementIn(node);
    const focusKey = active && node.contains(active) ? active.dataset.focusKey : '';
    node.textContent = '';

    const head = el('div', { className: 'fushi-settings-head' });
    const back = __fushiSettingsIconButton('back', __fushiHeadLabel('back'), __fushiCloseSettings);
    back.dataset.focusKey = 'back';
    head.append(back, __fushiSettingsText('span', 'fushi-settings-title', data.title));
    node.appendChild(head);

    const tabs = el('div', { className: 'fushi-settings-seg fushi-settings-tabs' });
    tabs.setAttribute('role', 'tablist');
    for (const p of data.pages) {
        const tab = __fushiSettingsText('button', 'fushi-settings-opt', p.label);
        tab.type = 'button';
        tab.setAttribute('role', 'tab');
        tab.setAttribute('aria-selected', p === page ? 'true' : 'false');
        tab.dataset.focusKey = 'tab-' + p.id;
        tab.addEventListener('click', () => {
            __fushiSettings.page = p.id;
            __fushiRenderSettings();
            __fushiPopupScroller().scrollTop = 0;
        });
        tabs.appendChild(tab);
    }
    __fushiSettingsArrowKeys(tabs);
    node.appendChild(tabs);

    // 缩小图只在调大小的那一页出现，不在每一页常驻。
    if (page.items.some((item) => item.id === data.size.widthId)) node.appendChild(__fushiSettingsPreview(data));
    if (page.zones) node.appendChild(__fushiSettingsZones(page.zones));
    for (const item of page.items) node.appendChild(__fushiSettingsRow(item));

    const all = el('button', { className: 'fushi-more-settings', type: 'button' });
    const chevron = el('span', { className: 'fushi-more-chevron' });
    chevron.innerHTML = iconSvg('forward');
    all.append(__fushiSettingsText('span', '', data.all), chevron);
    all.dataset.focusKey = 'all';
    all.addEventListener('click', () => { __fushiAskSettings({ op: 'all' }); });
    node.appendChild(all);

    if (focusKey) {
        const again = Array.from(node.querySelectorAll('[data-focus-key]')).find((n) => n.dataset.focusKey === focusKey);
        if (again) again.focus({ preventScroll: true });
    }
    __fushiSettingsFit();
}

// 短释义的弹窗很矮：和菜单一样，垫高内容让宿主把弹窗长高（面板开着期间的底线见
// __fushiReserveMenuRoom）。
function __fushiSettingsFit() {
    __fushiReserveMenuRoom(__fushiSettingsRoom());
}

function __fushiSettingsRoom() {
    return __fushiSettings ? __fushiSettings.node.offsetHeight : 0;
}

// 单选组：左右键换选项（与设置页的分段控件一致）。
function __fushiSettingsArrowKeys(group) {
    group.addEventListener('keydown', (e) => {
        const step = { ArrowLeft: -1, ArrowUp: -1, ArrowRight: 1, ArrowDown: 1 }[e.key];
        if (!step) return;
        const options = Array.from(group.querySelectorAll('button'));
        const next = options[options.indexOf(__fushiActiveElementIn(group)) + step];
        e.preventDefault();
        e.stopPropagation();
        if (next) { next.focus({ preventScroll: true }); next.click(); }
    });
}

function __fushiSettingsRow(item) {
    const row = el('div', { className: 'fushi-settings-row' });
    row.dataset.settingId = item.id;
    const text = el('div', { className: 'fushi-settings-label' });
    text.appendChild(__fushiSettingsText('span', '', item.title));
    if (item.hint) text.appendChild(__fushiSettingsText('span', 'fushi-settings-hint', item.hint));
    row.appendChild(text);
    const build = {
        switch: __fushiSettingsSwitch, choice: __fushiSettingsChoice,
        slider: __fushiSettingsSlider, stepper: __fushiSettingsStepper,
    }[item.type];
    row.classList.add('is-' + item.type);
    row.append(...build(item, text));
    return row;
}

function __fushiSettingsSwitch(item) {
    const button = el('button', { className: 'fushi-settings-switch', type: 'button' });
    button.setAttribute('role', 'switch');
    button.setAttribute('aria-checked', item.value ? 'true' : 'false');
    button.setAttribute('aria-label', item.title);
    button.dataset.focusKey = item.id;
    button.addEventListener('click', () => {
        const next = button.getAttribute('aria-checked') !== 'true';
        button.setAttribute('aria-checked', next ? 'true' : 'false');
        item.value = next;
        __fushiWritePopupSetting(item.id, next);
    });
    return [button];
}

function __fushiSettingsChoice(item) {
    const group = el('div', { className: 'fushi-settings-seg' });
    group.setAttribute('role', 'radiogroup');
    group.setAttribute('aria-label', item.title);
    for (const option of item.options) {
        const button = __fushiSettingsText('button', 'fushi-settings-opt', option.label);
        button.type = 'button';
        button.setAttribute('role', 'radio');
        button.setAttribute('aria-checked', option.value === item.value ? 'true' : 'false');
        button.dataset.focusKey = item.id + '=' + option.value;
        button.addEventListener('click', () => {
            for (const other of group.children) other.setAttribute('aria-checked', other === button ? 'true' : 'false');
            item.value = option.value;
            __fushiWritePopupSetting(item.id, option.value);
        });
        group.appendChild(button);
    }
    __fushiSettingsArrowKeys(group);
    return [group];
}

function __fushiSettingsSlider(item, text) {
    const range = el('input', { type: 'range', className: 'fushi-settings-range' });
    range.min = String(item.min);
    range.max = String(item.max);
    range.step = String(item.step);
    range.value = String(item.value);
    range.setAttribute('aria-label', item.title);
    range.dataset.focusKey = item.id;
    const readout = el('span', { className: 'fushi-settings-value' });
    const show = () => {
        const label = item.labels[Math.round((Number(range.value) - item.min) / item.step)] || range.value;
        readout.textContent = label;
        range.setAttribute('aria-valuetext', label);
        const span = item.max - item.min;
        range.style.setProperty('--fill', (span > 0 ? (Number(range.value) - item.min) / span * 100 : 0) + '%');
    };
    range.addEventListener('input', show);
    // 松手才写：拖动途中每一格都重画弹窗没有意义。
    let release = null;
    let pointerId = null;
    let pressed = null;
    const letGo = () => {
        window.removeEventListener('pointerup', up, true);
        window.removeEventListener('pointercancel', up, true);
        if (release) release();
        release = null;
        pointerId = null;
    };
    range.addEventListener('change', () => {
        item.value = Number(range.value);
        __fushiWritePopupSetting(item.id, item.value);
        letGo();
    });
    // change 排在 pointerup 之后：滑块动过就等它来放手，没动过不会有 change。与按下那一刻的滑块比，
    // 不与 item.value 比：真值可以不在档位上（拖把手 / 拖圆点写任意整数），滑块画的是吸附后的那一档。
    const up = (event) => {
        if (event.pointerId !== pointerId) return;
        // 手势被系统取消时可能没有 change，撤销未提交的拖动并释放面板刷新。
        if (event.type === 'pointercancel') {
            range.value = String(item.value);
            show();
            letGo();
        } else if (range.value === pressed) {
            letGo();
        }
    };
    range.addEventListener('pointerdown', (event) => {
        if (release) return;
        pointerId = event.pointerId;
        pressed = range.value;
        release = __fushiHoldSettings();
        window.addEventListener('pointerup', up, true);
        window.addEventListener('pointercancel', up, true);
    });
    show();
    text.classList.add('has-value');
    text.insertBefore(readout, text.children[1] || null);
    return [range];
}

function __fushiSettingsStepper(item) {
    const box = el('div', { className: 'fushi-settings-stepper' });
    const step = (dir) => () => {
        let next = Number(item.value) + dir;
        if (item.min !== undefined) next = Math.max(Math.max(1, item.min), next);
        if (item.max !== undefined) next = Math.min(item.max, next);
        item.value = next;
        show();
        __fushiWritePopupSetting(item.id, next);
    };
    const less = __fushiSettingsIconButton('remove', item.title + ' −', step(-1));
    const more = __fushiSettingsIconButton('add', item.title + ' +', step(1));
    less.dataset.focusKey = item.id + '-';
    more.dataset.focusKey = item.id + '+';
    const readout = el('span', { className: 'fushi-settings-value' });
    const show = () => {
        readout.textContent = String(Math.round(Number(item.value) * 100) / 100) + (item.suffix ? ' ' + item.suffix : '');
    };
    show();
    box.append(less, readout, more);
    return [box];
}

// ---------- 按钮三区 ----------
// 拖动换档 / 排序；键盘左右排序、上下换档；点一下弹出菜单选档。
function __fushiSettingsZones(zones) {
    const box = el('div', { className: 'fushi-settings-zones' });
    for (const zone of zones) {
        const node = el('div', { className: 'fushi-settings-zone' });
        node.dataset.tier = zone.tier;
        node.appendChild(__fushiSettingsText('div', 'fushi-settings-zone-name', zone.label));
        const chips = el('div', { className: 'fushi-settings-chips' });
        for (const button of zone.buttons) chips.appendChild(__fushiSettingsChip(button, zone, zones));
        node.appendChild(chips);
        box.appendChild(node);
    }
    return box;
}

function __fushiPlaceHeadButton(slot, tier, before) {
    const { zones } = __fushiSettings.data.pages.find((p) => p.zones);
    const from = zones.find((z) => z.buttons.some((b) => b.slot === slot));
    const [button] = from.buttons.splice(from.buttons.findIndex((b) => b.slot === slot), 1);
    const to = zones.find((z) => z.tier === tier).buttons;
    const at = before ? to.findIndex((b) => b.slot === before) : -1;
    to.splice(at < 0 ? to.length : at, 0, button);
    __fushiRenderSettings();
    __fushiWritePopupSetting('card_creation.popup_buttons.list', { slot, tier, before: before || null });
}

function __fushiSettingsChip(button, zone, zones) {
    const chip = __fushiSettingsText('button', 'fushi-settings-chip', button.label);
    chip.type = 'button';
    chip.dataset.slot = button.slot;
    chip.dataset.focusKey = 'chip-' + button.slot;
    const slots = zone.buttons.map((b) => b.slot);
    const at = slots.indexOf(button.slot);
    const shift = (step) => {
        if (at + step < 0 || at + step >= slots.length) return;
        __fushiPlaceHeadButton(button.slot, zone.tier, step < 0 ? slots[at - 1] : slots[at + 2]);
    };
    const tiers = zones.filter((z) => z.tier === zone.tier || button.tiers.includes(z.tier));
    chip.addEventListener('keydown', (e) => {
        const sideways = { ArrowLeft: -1, ArrowRight: 1 }[e.key];
        const updown = { ArrowUp: -1, ArrowDown: 1 }[e.key];
        if (!sideways && !updown) return;
        e.preventDefault();
        e.stopPropagation();
        if (sideways) { shift(sideways); return; }
        const target = tiers[tiers.indexOf(zone) + updown];
        if (target) __fushiPlaceHeadButton(button.slot, target.tier, null);
    });
    chip.addEventListener('click', () => {
        if (chip.dataset.dragged === '1') { chip.dataset.dragged = ''; return; }
        __fushiTocOpenMenu(chip, {
            kind: 'headTier',
            ariaLabel: button.label,
            rows: tiers.map((z) => ({
                kind: 'item', label: z.label, current: z.tier === zone.tier,
                onActivate: () => {
                    __fushiTocCloseMenu();
                    if (z.tier !== zone.tier) __fushiPlaceHeadButton(button.slot, z.tier, null);
                },
            })),
        });
    });
    chip.addEventListener('pointerdown', (e) => __fushiSettingsDragChip(e, chip, tiers.map((z) => z.tier)));
    return chip;
}

function __fushiSettingsDragChip(e, chip, tiers) {
    if (e.button > 0) return;
    const { clientX, clientY, pointerId } = e;
    const node = __fushiSettings.node;
    let target = null;
    const release = __fushiHoldSettings();
    const mark = el('span', { className: 'fushi-settings-drop' });
    const move = (ev) => {
        if (ev.pointerId !== pointerId) return;
        const dx = ev.clientX - clientX;
        const dy = ev.clientY - clientY;
        if (chip.dataset.dragged !== '1') {
            if (Math.hypot(dx, dy) < NAV_DRAG_SLOP) return;
            chip.dataset.dragged = '1';
            chip.classList.add('is-dragging');
        }
        ev.preventDefault();
        const zoom = __fushiPopupContentZoom();
        chip.style.transform = `translate(${dx / zoom}px, ${dy / zoom}px)`;
        target = __fushiSettingsDropTarget(node, chip, tiers, ev.clientX, ev.clientY);
        if (target) target.chips.insertBefore(mark, target.before);
        else mark.remove();
    };
    const end = (ev) => {
        if (ev.pointerId !== pointerId) return;
        window.removeEventListener('pointermove', move, true);
        window.removeEventListener('pointerup', end, true);
        window.removeEventListener('pointercancel', end, true);
        chip.classList.remove('is-dragging');
        chip.style.transform = '';
        mark.remove();
        if (chip.dataset.dragged === '1') {
            // 紧随其后的 click 不算点按；它没来（松手在别处）也别把下一次点按吃掉。
            setTimeout(() => { chip.dataset.dragged = ''; }, 0);
            if (ev.type === 'pointerup' && target) {
                __fushiPlaceHeadButton(chip.dataset.slot, target.tier, target.before ? target.before.dataset.slot : null);
            }
        }
        release();
    };
    window.addEventListener('pointermove', move, true);
    window.addEventListener('pointerup', end, true);
    window.addEventListener('pointercancel', end, true);
}

// 指针落在哪一档、插在哪颗前面。那一档不收这颗（固定显示的按钮等）时没有落点。
function __fushiSettingsDropTarget(node, chip, tiers, x, y) {
    for (const zone of node.querySelectorAll('.fushi-settings-zone')) {
        const r = zone.getBoundingClientRect();
        if (y < r.top || y > r.bottom) continue;
        if (!tiers.includes(zone.dataset.tier)) return null;
        const chips = zone.querySelector('.fushi-settings-chips');
        const others = Array.from(chips.querySelectorAll('.fushi-settings-chip')).filter((c) => c !== chip);
        const before = others.find((c) => {
            const b = c.getBoundingClientRect();
            return y < b.bottom && (y < b.top || x < b.left + b.width / 2);
        }) || null;
        return { tier: zone.dataset.tier, chips, before };
    }
    return null;
}

// ---------- 缩小图 ----------
// 屏幕、被查的词、弹窗落点全由宿主按真弹窗同一套几何算好，这里只按比例画；右下角圆点拖着改最大宽高。
function __fushiSettingsPreview(data) {
    const wrap = el('div', { className: 'fushi-settings-preview' });
    const frame = el('div', { className: 'fushi-settings-screen' });
    const word = el('div', { className: 'fushi-settings-word' });
    const popup = el('div', { className: 'fushi-settings-mini' });
    const caption = __fushiSettingsText('div', 'fushi-settings-hint', '');
    __fushiSettingsMiniPopup(popup);
    const grip = el('button', { className: 'fushi-settings-grip', type: 'button' });
    grip.setAttribute('aria-hidden', 'true');
    grip.tabIndex = -1; // 键盘用「大小」页的两条滑杆
    popup.appendChild(grip);
    frame.append(word, popup);
    wrap.append(frame, caption);
    let scale = 1;
    const place = (p) => {
        scale = Math.min(280 / p.screen.width, 150 / p.screen.height);
        const put = (n, box) => {
            n.style.left = box.left * scale + 'px';
            n.style.top = box.top * scale + 'px';
            n.style.width = box.width * scale + 'px';
            n.style.height = box.height * scale + 'px';
        };
        frame.style.width = p.screen.width * scale + 'px';
        frame.style.height = p.screen.height * scale + 'px';
        put(word, p.word);
        put(popup, p.popup);
        // 弹窗缩窄到放不下那么多列时，真弹窗会减列，图里也跟着减。
        const fits = Math.max(1, Math.floor(p.popup.width / __fushiPopupContentZoom() / __fushiDictColumnFloor()));
        popup.querySelectorAll('.fushi-settings-mini-body > span').forEach((column, i) => {
            column.style.display = i < fits ? '' : 'none';
        });
        caption.textContent = p.caption;
    };
    place(data.preview);
    grip.addEventListener('pointerdown', (e) => __fushiSettingsDragSize(e, data, () => scale, place));
    return wrap;
}

// 拖出来的大小按画出来的像素交给宿主：换成设置里的数、夹到设置行的上下限、量落点都在宿主那边，和真
// 弹窗同一套。只动真正拖过的那一维——上限可能比屏幕还大，只上下拖时不能顺手把宽度改成此刻画出来的宽。
function __fushiSettingsDragSize(e, data, scaleOf, place) {
    if (e.button > 0) return;
    e.preventDefault();
    const start = data.preview;
    const zoom = __fushiPopupContentZoom();
    const release = __fushiHoldSettings();
    const want = {};
    let wide = false;
    let tall = false;
    let shown = start;
    let asking = null;
    let asked = '';
    const ask = async () => {
        while (JSON.stringify(want) !== asked) {
            asked = JSON.stringify(want);
            const reply = await __fushiAskSettings(Object.assign({ op: 'preview' }, want));
            if (reply && reply.preview) {
                shown = reply.preview;
                place(shown);
            }
        }
        asking = null;
    };
    const move = (ev) => {
        const dx = ev.clientX - e.clientX;
        const dy = ev.clientY - e.clientY;
        wide = wide || Math.abs(dx) >= NAV_DRAG_SLOP;
        tall = tall || Math.abs(dy) >= NAV_DRAG_SLOP;
        const k = scaleOf() * zoom;
        // 从画出来的大小起拖：拖动要立刻看得到变化。
        if (wide) want.width = start.popup.width + dx / k;
        if (tall) want.height = start.popup.height + dy / k;
        if ((wide || tall) && !asking) asking = ask();
    };
    const end = async (ev) => {
        window.removeEventListener('pointermove', move, true);
        window.removeEventListener('pointerup', end, true);
        window.removeEventListener('pointercancel', end, true);
        try {
            await asking;
            if (ev.type !== 'pointerup') { place(start); return; }
            if (wide) __fushiWritePopupSetting(data.size.widthId, shown.maxWidth);
            if (tall) __fushiWritePopupSetting(data.size.heightId, shown.maxHeight);
        } catch (err) {
            window.__fushiReportCaughtError('popupSettings', err);
            place(start);
        } finally {
            release();
        }
    };
    window.addEventListener('pointermove', move, true);
    window.addEventListener('pointerup', end, true);
    window.addEventListener('pointercancel', end, true);
}

// 词头行、常驻按钮、列数、外侧的跳转条都照弹窗此刻的设置画。
function __fushiSettingsMiniPopup(popup) {
    const head = el('div', { className: 'fushi-settings-mini-head' });
    head.appendChild(el('i', { className: 'is-word' }));
    const pinned = __fushiSettings.data.pages[0].zones.find((z) => z.tier === 'pinned');
    const count = Math.min(5, pinned ? pinned.buttons.length : 0);
    for (let i = 0; i < count; i++) head.appendChild(el('i', { className: 'is-button' }));
    popup.appendChild(head);
    const columns = Math.max(1, Math.min(4, parseInt(
        getComputedStyle(document.documentElement).getPropertyValue('--dict-columns'), 10) || 1));
    const body = el('div', { className: 'fushi-settings-mini-body' });
    for (let c = 0; c < columns; c++) {
        const column = el('span');
        for (let i = 0; i < 4; i++) column.appendChild(el('i'));
        body.appendChild(column);
    }
    popup.appendChild(body);
    if (window.popupNavButtons === true) {
        const nav = el('span', { className: 'fushi-settings-mini-nav' });
        if (window.popupNavTabs === true) nav.classList.add('is-tabs');
        if (window.popupNavLeft === true) nav.classList.add('is-left');
        for (let i = 0; i < (window.popupNavTabs === true ? 5 : 1); i++) nav.appendChild(el('b'));
        nav.style.top = 21 + __fushiNavRatio() * 58 + '%';
        popup.appendChild(nav);
    }
}
