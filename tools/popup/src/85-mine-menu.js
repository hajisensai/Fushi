// ===== 长按 / 右键「＋」的菜单（查词弹窗重设计第二批）=====
// 还没制过卡时，长按 / 右键 / 菜单键打开它，三段都是「换个方式制这一张」：
//   · 牌组：把这张卡制到点的那个牌组，只管这一张，不改平时用的牌组（切换牌组是「⋯」里的另一颗）；
//   · 制卡方案：等于点那颗「+名字」按钮，它收在「⋯」里也能从这里点到；
//   · 高级制卡。
// 宿主给不出的段不出现，三段都没有就不拦原生菜单。制过卡（✓）时这个手势仍是覆写 / 新增 / 查看，
// 见 bindMinedCardManageTriggers。
var __fushiMiningDecks = null; // { decks: [名字], current: 名字 }；上次问到的，开菜单先用它再刷新
var __fushiMiningDecksPending = null;

function __fushiRefreshMiningDecks() {
    if (!fushiHasBridge('miningDecks')) return Promise.resolve();
    if (!__fushiMiningDecksPending) {
        __fushiMiningDecksPending = Promise.resolve(__fushiPopupBridge.callHandler('miningDecks')).then((reply) => {
            const decks = reply && Array.isArray(reply.decks) ? reply.decks.filter((d) => typeof d === 'string' && d) : [];
            __fushiMiningDecks = { decks, current: reply && typeof reply.current === 'string' ? reply.current : '' };
        }, (e) => {
            window.__fushiReportCaughtError('miningDecks', e);
        }).finally(() => { __fushiMiningDecksPending = null; });
    }
    return __fushiMiningDecksPending;
}

function __fushiMineMenuSchemes(button) {
    const entry = button.closest('.entry');
    return entry ? Array.from(entry.querySelectorAll('.mine-scheme-button'))
        .filter((b) => !b.classList.contains('fushi-user-hidden')) : [];
}

// 此刻有没有东西可列。牌组没问过（null）时按有算：问回来是空的，下一次就不再拦。
function __fushiMineMenuAvailable(button) {
    if (button.dataset.mining === '1' || button.dataset.queued === '1') return false;
    const decks = fushiHasBridge('miningDecks') && (!__fushiMiningDecks || __fushiMiningDecks.decks.length > 0);
    return decks || typeof button.__fushiOpenAdvanced === 'function' || __fushiMineMenuSchemes(button).length > 0;
}

// 宿主自己的右键菜单按这个标记让位（dictionary_popup_webview 的 kPopupOwnedContextMenuSelector）。
function __fushiMarkMineMenu(button) {
    button.dataset.mineMenu = __fushiMineMenuAvailable(button) ? '1' : '';
}

function __fushiMineMenuIsOpen(button) {
    return !!(__fushiTocMenu && __fushiTocMenu.kind === 'mine' && __fushiTocMenu.anchor === button);
}

async function __fushiOpenMineMenu(button) {
    const stale = !!__fushiMiningDecks;
    const fresh = __fushiRefreshMiningDecks();
    if (!stale) await fresh;
    if (!button.isConnected) return;
    const known = __fushiMiningDecks || { decks: [], current: '' };
    const pick = (action) => () => { __fushiTocCloseMenu(); action(); };
    const entry = button.closest('.entry');
    const index = entry ? Array.from(entry.parentNode.querySelectorAll(':scope > .entry')).indexOf(entry) : 0;
    const decks = known.decks.map((name) => ({
        kind: 'item', label: name, current: name === known.current,
        onActivate: pick(() => window.fushiPopupMineEntryByIndex(index, { deck: name })),
    }));
    const others = __fushiMineMenuSchemes(button).map((node) => ({
        kind: 'action', icon: node.dataset.mined === '1' ? 'mined' : 'add', label: node.dataset.mineSchemeLabel || '',
        onActivate: pick(() => node.click()),
    }));
    if (typeof button.__fushiOpenAdvanced === 'function') {
        others.push({
            kind: 'action', icon: 'tune', label: __fushiHeadLabel('advanced'),
            onActivate: pick(button.__fushiOpenAdvanced),
        });
    }
    for (const b of (window.__fushiRoot || document).querySelectorAll('.mine-button')) __fushiMarkMineMenu(b);
    if (!decks.length && !others.length) return;
    // 牌组可能很多，自己滚；方案与高级制卡固定在下面，一眼看得到。
    __fushiTocOpenMenu(button, {
        kind: 'mine',
        title: decks.length ? __fushiHeadLabel('mineTo') : '',
        ariaLabel: __fushiHeadLabel('mineTo'),
        rows: decks.length ? decks : others,
        footer: decks.length ? others : null,
    });
}
