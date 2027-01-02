// BUG-260: finer mouse-wheel scroll granularity for the lookup popup.
//
// The popup has no wheel listener of its own, so wheel events fell through to
// the WebView's native page scroll, which steps a fixed, coarse number of CSS
// px per notch. Worse, dictionary_popup_webview injects
// `document.documentElement.style.zoom` (popupContentZoom, follows UI scale +
// dictionary font size): a scroll of D *layout* px moves D*zoom px on screen,
// so any zoom>1 amplifies the already-coarse native step and each notch jumps
// even further. Result: scrolling feels chunky, unlike a normal web page.
//
// Take over 'wheel' (passive:false so preventDefault works), normalize the
// delta across deltaMode (LINE/PAGE report in lines/pages, not px), apply a
// smaller fraction so a single notch travels a browser-like distance, cap one
// unusually large device delta in visual pixels, then divide the layout-px
// scroll amount by the current zoom so the *visual* step is the same regardless
// of zoom (a V-px visual move needs V/zoom layout px). behavior:auto keeps it
// crisp (no smooth-scroll lag stacking up across rapid notches).
//
// Inner vertically-scrollable containers (the description overlay, any glossary
// element with its own y-overflow) keep native scroll until they hit a boundary,
// so nested scroll regions are not stolen — only the main document scroll, which
// is the coarse one, is refined.
const POPUP_WHEEL_PIXEL_FACTOR = 0.48;      // fraction of the raw px delta (coarse mouse notch)
const POPUP_WHEEL_MAX_VISUAL_STEP = 120;    // px cap after scaling, before zoom
const POPUP_WHEEL_LINE_HEIGHT = 16;         // px per line for deltaMode === LINE
// BUG-870: a precision touchpad / high-resolution wheel reports deltaMode=PIXEL
// with small per-frame deltas; the coarse-mouse downscale (tuned for a notch,
// deltaY≈100-120) makes those devices too slow — the "very hard to scroll"
// symptom. A pixel-mode frame whose |deltaY| is below this many px is treated as a
// fine device and scrolls ~1:1 (factor 1.0, still zoom-corrected); at/above it is a
// coarse mouse notch and keeps the 0.48 taming. A mouse notch on WebView2/Chromium
// is ≈100px, well above this; slow touchpad frames are well below.
const POPUP_WHEEL_MOUSE_NOTCH_PX = 60;
const POPUP_WHEEL_TRACKPAD_FACTOR = 1.0;    // fine devices: natural 1:1, no downscale
// TODO-1387: a wheel frame counts as "horizontal" (left to native) only when the
// horizontal delta leads the vertical delta by MORE than this many px. A touchpad
// two-finger *vertical* scroll carries horizontal jitter that momentarily exceeds
// deltaY; without this slack those frames were dropped and the scroll felt choppy.
const POPUP_WHEEL_HORIZONTAL_MARGIN = 6;
// TODO-1387: sub-pixel wheel remainder carried across events (see the wheel
// handler for the full rationale). Keyed to the surface being scrolled and reset
// after an idle gap so a stale carry can never trigger a delayed jump.
const POPUP_WHEEL_RESIDUAL_IDLE_MS = 200;
let _popupWheelResidual = 0;
let _popupWheelResidualSurface = null;
let _popupWheelResidualAt = 0;
// BUG-870: device-class latch for the current gesture. A small pixel-mode frame
// marks the stream as a fine device (touchpad / hi-res wheel); it stays latched
// until the idle/surface reset so one occasional large mid-fling frame is not
// mis-classified as a coarse mouse notch and momentarily over-tamed.
let _popupWheelFineDevice = false;
// BUG-2834: 粗滚轮一格不再 behavior:auto 瞬跳——以 rAF 指数缓动走到目标，连拨从
// 尚未到达的目标继续累加（与正文阅读器 kContinuousWheelScrollJs、Flutter 侧
// SmoothWheelScrollScope 同一手感）。距离不变（仍是 48px 视觉步长 / zoom），只补
// 插值。触控板 / 高精度滚轮本身连续上报，仍 1:1 同步；墨水屏瞬时模式不缓动。缓动
// 途中表面被别处滚动（键盘、跳词条、scrollIntoView）就让位；贴边就停。
const POPUP_WHEEL_EASE_FACTOR = 0.18;
const POPUP_WHEEL_EASE_SNAP_PX = 0.5;
let _popupWheelEase = null; // { surface, target, pos, raf }
function popupWheelEaseRead(surface) {
    return surface ? surface.scrollTop : window.scrollY;
}
function popupWheelMove(surface, delta) {
    if (surface) { surface.scrollBy({ top: delta, behavior: 'auto' }); }
    else { window.scrollBy({ top: delta, behavior: 'auto' }); }
}
function popupWheelEaseStop() {
    const ease = _popupWheelEase;
    _popupWheelEase = null;
    if (ease && ease.raf && typeof cancelAnimationFrame === 'function') {
        cancelAnimationFrame(ease.raf);
    }
}
function popupWheelEaseFrame() {
    const ease = _popupWheelEase;
    if (!ease) return;
    ease.raf = 0;
    const shown = popupWheelEaseRead(ease.surface);
    if (Math.abs(shown - ease.pos) > 2) { _popupWheelEase = null; return; }
    const remaining = ease.target - ease.pos;
    const next = Math.abs(remaining) <= POPUP_WHEEL_EASE_SNAP_PX
        ? ease.target
        : ease.pos + remaining * POPUP_WHEEL_EASE_FACTOR;
    popupWheelMove(ease.surface, next - shown);
    const stuck = Math.abs(next - shown) >= 1 &&
        Math.abs(popupWheelEaseRead(ease.surface) - shown) < 0.5;
    if (stuck || next === ease.target) { _popupWheelEase = null; return; }
    ease.pos = next;
    ease.raf = requestAnimationFrame(popupWheelEaseFrame);
}
function popupWheelEaseBy(surface, step) {
    if (typeof requestAnimationFrame !== 'function') {
        popupWheelMove(surface, step);
        return;
    }
    let ease = _popupWheelEase;
    const forward = step > 0;
    if (!ease || ease.surface !== surface || (ease.target > ease.pos) !== forward) {
        popupWheelEaseStop();
        const shown = popupWheelEaseRead(surface);
        ease = { surface, target: shown, pos: shown, raf: 0 };
        _popupWheelEase = ease;
    }
    ease.target += step;
    if (!ease.raf) ease.raf = requestAnimationFrame(popupWheelEaseFrame);
}
// BUG-2284: 墨水屏「瞬时滚动」（app 设置 lookup.popup_instant_scroll，经
// popup_settings_injection / 扩展 theme 下发 window.__fushiPopupInstantScroll）。
// 墨水屏刷一次全屏才划算，按 delta 比例的连续滚动会一路刷出残影；开启后滚轮改成
// 「每次手势跳固定距离」——步长 = 被滚表面视口高度 × VIEWPORT_FRACTION，乘用户的
// 滚轮速度倍率后夹在 [MIN_STEP, 一屏] 内（永不跳过整屏内容），并在 COOLDOWN_MS 内
// 吃掉后续帧：触控板一次惯性滑动会连发几十帧，不合并就直接跳到底。
const POPUP_EINK_WHEEL_VIEWPORT_FRACTION = 0.5; // 一次跳半屏
const POPUP_EINK_WHEEL_MIN_STEP = 48;           // 视口异常小时的下限（布局 px）
const POPUP_EINK_WHEEL_COOLDOWN_MS = 140;       // 一次手势内的跳跃合并窗口
let _popupEinkWheelAt = 0;
// 步长比例用户可调：滚轮 / 触摸各一个旋钮（app 设置 lookup.popup_instant_scroll_
// {wheel,touch}_step，偏好 popup_instant_scroll_{wheel,touch}_step）。in-app 由
// popup_settings_injection 注入 window.__fushiPopupInstantScroll{Wheel,Touch}Step；
// 扩展经查词响应 theme 的 --fushi-instant-scroll-wheel-step 由 content.js /
// side-panel.js 设同名全局（触摸半边扩展侧不挂，见 BUG-2415 块注释）。缺省 / 非法
// → 上面的 VIEWPORT_FRACTION 常量，即改前行为；夹在 [0.1, 1]，与 Dart 侧 clamp 同界。
const POPUP_EINK_STEP_FRACTION_MIN = 0.1;
function popupEinkStepFraction(value, fallback) {
    if (typeof value !== 'number' || !isFinite(value) || value <= 0) return fallback;
    return Math.min(1, Math.max(POPUP_EINK_STEP_FRACTION_MIN, value));
}
// 被滚表面的视口高度，单位与 scrollBy 的实参一致（布局 px）。扩展的滚动者是 shadow
// host（zoom 设在 host 上，clientHeight 已是它自己的布局 px）；in-app 滚 document，
// window.innerHeight 是视觉 px，要除以 documentElement 的 zoom 才是布局 px。
function popupEinkWheelExtent(scroller) {
    if (scroller && scroller.clientHeight > 0) return scroller.clientHeight;
    return (window.innerHeight || 0) / popupCurrentZoom(null);
}
function popupCurrentZoom(scroller) {
    // BUG-688: read the zoom of the surface we are about to scroll. The in-app
    // popup zooms document.documentElement (popup_settings_injection.dart sets
    // documentElement.style.zoom); the extension floating popup zooms the shadow
    // host instead (content.js fushiRender sets host.style.zoom). Inner scrollable
    // elements inside the in-app document inherit documentElement's zoom.
    const raw = (scroller && scroller.style && scroller.style.zoom) ||
        (document.documentElement && document.documentElement.style && document.documentElement.style.zoom);
    const z = parseFloat(raw);
    return (Number.isFinite(z) && z > 0) ? z : 1;
}
// Normalize a wheel delta (any axis) to CSS pixels, accounting for deltaMode.
function popupWheelDeltaToPixels(delta, deltaMode, pageExtent) {
    if (deltaMode === 1 /* DOM_DELTA_LINE */) {
        return delta * POPUP_WHEEL_LINE_HEIGHT;
    }
    if (deltaMode === 2 /* DOM_DELTA_PAGE */) {
        return delta * (pageExtent || POPUP_WHEEL_LINE_HEIGHT);
    }
    return delta; // DOM_DELTA_PIXEL
}
function popupIsNonNotchWheelDelta(wd) {
    if (typeof wd !== 'number' || !Number.isFinite(wd) || wd === 0) return false;
    const abs = Math.abs(wd);
    // 原生层跨帧保留亚单位滚轮余量（|residual| < 1）时，触控板下滑残余与随后反向的
    // 物理鼠标滚轮首格（±120）相加可能截断成 ±119 或 ±121；给 120 整数倍留 ±1 容差，
    // 既杜绝物理鼠标首格误锁成细粒度设备，又完整识别触控板细粒度/快滑非整格帧。
    if (abs < 119) return true;
    const rem = abs % 120;
    return rem > 1 && rem < 119;
}
function popupClampWheelVisualStep(step) {
    if (!Number.isFinite(step) || step === 0) {
        return 0;
    }
    if (Math.abs(step) <= POPUP_WHEEL_MAX_VISUAL_STEP) {
        return step;
    }
    return Math.sign(step) * POPUP_WHEEL_MAX_VISUAL_STEP;
}
let _popupWheelTargetCacheKey = null;
let _popupWheelTargetCacheAt = 0;
let _popupWheelTargetCacheList = null;

function popupVerticalOverflowAncestors(target) {
    const now = typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now();
    if (target && target === _popupWheelTargetCacheKey &&
        _popupWheelTargetCacheList !== null &&
        (now - _popupWheelTargetCacheAt) <= POPUP_WHEEL_RESIDUAL_IDLE_MS) {
        _popupWheelTargetCacheAt = now;
        return _popupWheelTargetCacheList;
    }
    const host = __fushiShadowHost();
    let node = (target && target.nodeType === Node.TEXT_NODE)
        ? target.parentElement : target;
    const list = [];
    while (node && node !== host && node !== document.body && node !== document.documentElement) {
        const style = window.getComputedStyle(node);
        const oy = style && style.overflowY;
        if (oy === 'auto' || oy === 'scroll') {
            const ox = style && style.overflowX;
            // BUG-3288 同类陷阱：横向滚动包装（overflow-x: auto）会把 overflow-y: visible
            // 隐式提升成 auto，注音/行高溢出 1–6px 就被误判成纵向滚动容器。
            const minOverflow = (ox === 'auto' || ox === 'scroll') ? 8 : 2;
            list.push({ node, minOverflow });
        }
        node = node.parentElement;
    }
    _popupWheelTargetCacheKey = target || null;
    _popupWheelTargetCacheAt = now;
    _popupWheelTargetCacheList = list;
    return list;
}

function popupFindInnerVerticalScroller(target, deltaPx) {
    const candidates = popupVerticalOverflowAncestors(target);
    for (let i = 0; i < candidates.length; i++) {
        const { node, minOverflow } = candidates[i];
        if (node.scrollHeight <= node.clientHeight + minOverflow) continue;
        const atTop = node.scrollTop <= 0.5;
        const atBottom = node.scrollTop + node.clientHeight >= node.scrollHeight - 1;
        if ((deltaPx < 0 && !atTop) || (deltaPx > 0 && !atBottom)) {
            return node;
        }
    }
    return null;
}

// Walk up from the event target looking for an ancestor that can still consume
// this vertical wheel natively (it scrolls on Y and is not yet at the boundary
// in the wheel's direction). In native browsers / extension content scripts we
// leave the event to the browser's compositor; in-app WebView2 receives synthetic
// SendMouseInput(WHEEL) ticks whose native handler suffers BUG-5555 smooth-scroll
// resets and 500ms boundary scroll-latching, so in-app returns false here and
// drives the matched inner scroller 1:1 below.
function popupAncestorAbsorbsVerticalWheel(target, deltaPx) {
    if (typeof window !== 'undefined' && window.flutter_inappwebview) {
        return false;
    }
    return popupFindInnerVerticalScroller(target, deltaPx) !== null;
}
// 查词弹窗 scope 的滚轮绑定（scope 全部动作：上/下一个词条 = Yomitan 的 Next/Previous
// entry，默认 Alt+滚轮下/上；制卡 / 发音默认不绑）。in-app 与 app 外由
// popup_settings_injection 注入 window.__fushiPopupWheelBindings 覆盖成用户在「快捷键」
// 设置里配的绑定；浏览器扩展没有那条注入通道，就吃这里的默认值。
const FUSHI_POPUP_WHEEL_DEFAULT_BINDINGS = {
    mine: [],
    next: [{ dir: 'down', mods: ['alt'] }],
    prev: [{ dir: 'up', mods: ['alt'] }],
    audio: [],
    toc: [],
    find: [],
};
// 本次 wheel 事件命中哪个弹窗动作（FUSHI_POPUP_ACTIONS 之一）/ null。
// 判据：deltaY 的符号给方向，修饰键集合全等（fushiPopupMatchAction）。裸滚轮永远留给
// 内容滚动，绝不劫持。
function popupWheelAction(e) {
    const raw = window.__fushiPopupWheelBindings;
    const cfg = (raw && typeof raw === 'object')
        ? raw
        : FUSHI_POPUP_WHEEL_DEFAULT_BINDINGS;
    const dir = e.deltaY > 0 ? 'down' : (e.deltaY < 0 ? 'up' : null);
    if (!dir) return null;
    const pressed = fushiPopupPressedMods(e);
    if (pressed.length === 0) return null;
    return fushiPopupMatchAction(cfg, pressed, (b) => b.dir === dir);
}
/* BUG-1078: this listener is non-passive by necessity (it preventDefault()s to
   re-implement popup scrolling), but a RESIDENT non-passive document wheel
   listener forces the browser off the compositor fast-scroll path on every page
   the extension content script touches. Two-part fix:
   - in-app popup WebView (no chrome.runtime): the document IS the popup — keep
     the resident document listener exactly as before (BUG-1026 wheel speed,
     BUG-1065 DPR parity and the Alt+wheel entry navigation all live here);
   - extension content script: never attach to document. The handler is exposed
     as window.__fushiPopupWheelListener and content.js mounts it on the popup
     shadow host ({passive:false}) when the popup is created, unmounting it in
     fushiRemoveContainer — host pages carry ZERO non-passive wheel listeners
     while no popup is open. */
const __fushiPopupWheelListener = (e) => {
    // BUG-1078 前置早退：先用最廉价的判定（一次 composedPath + indexOf）解析滚轮
    // 表面。扩展 content script 里滚轮不在弹窗 shadow 内 ⇒ 与弹窗无关，立即放行
    // 原生滚动——昂贵的祖先 getComputedStyle/scrollHeight 遍历和词条导航判定都不再
    // 为宿主页滚轮买单。（BUG-732 的放行守卫从 preventDefault 前挪到最前；挂载本身
    // 已随 BUG-1078 懒装到 shadow host，此守卫是纵深防御 + in-app/扩展共用判据。）
    let scroller = __fushiWheelScroller(e);
    const inExtensionContentScript =
        typeof chrome !== 'undefined' && !!(chrome.runtime && chrome.runtime.id);
    if (!scroller && inExtensionContentScript) return;
    // 反馈 UIF7NkYCjL：弹窗里的滚轮一律不许冒泡到宿主页。下面几条早退（Ctrl 缩放、
    // 横滚、祖先自己能滚、词条导航 blocked）只是「不接管滚动」，事件却会继续冒到站点——
    // b 站播放器在祖先上监听 wheel 调音量。只截传播、不 preventDefault，原生滚动照常。
    if (scroller && inExtensionContentScript) e.stopPropagation();
    // 弹窗动作的滚轮绑定先于一切滚动处理判定（否则 ctrlKey 早退会吃掉 Ctrl 系绑定）。
    // 只有动作真的执行了（fushiPopupRunAction 返回 true）才吞掉事件：单词条 / 已到首尾、
    // 没有可点的制卡 / 发音按钮时，这一帧继续走下面的正常滚动，弹窗不会「按住 Alt 就
    // 滚不动」。作用域判据由上面的前置早退保证：走到这里的滚轮要么在弹窗 shadow 内
    // （扩展），要么整份文档就是弹窗（in-app）。
    const popupAction = popupWheelAction(e);
    if (popupAction && window.fushiPopupRunAction(popupAction) === true) {
        e.preventDefault();
        return;
    }
    // Ignore zoom gestures (ctrl+wheel / pinch) and predominantly-horizontal wheels.
    if (e.ctrlKey) return;
    // TODO-1387: treat a frame as horizontal (leave it to native) only when the
    // horizontal delta clearly leads the vertical one. Strict '>' (was '<=') keeps
    // 45deg / equal-magnitude frames scrolling vertically instead of dropping them;
    // the HORIZONTAL_MARGIN slack stops touchpad horizontal jitter from shredding a
    // genuine vertical two-finger scroll frame-by-frame. A pure horizontal wheel
    // (deltaY 0) or shift+wheel still falls through to native scrolling.
    const absY = Math.abs(e.deltaY);
    const absX = Math.abs(e.deltaX);
    if (absY === 0) return;
    if (absX > absY + POPUP_WHEEL_HORIZONTAL_MARGIN) return;
    const deltaPx = popupWheelDeltaToPixels(e.deltaY, e.deltaMode, window.innerHeight);
    if (deltaPx === 0) return;
    if (popupAncestorAbsorbsVerticalWheel(__fushiEventTarget(e), deltaPx)) return;
    if (!scroller) {
        const innerScroller = popupFindInnerVerticalScroller(__fushiEventTarget(e), deltaPx);
        if (innerScroller) scroller = innerScroller;
    }
    __fushiNoteUserScrollInput();
    // BUG-732: 这段缩放平滑滚动只服务查词弹窗。扩展里弹窗是宿主页上的 shadow 覆盖层，
    // __fushiWheelScroller 仅当滚轮 composedPath 穿过弹窗 shadow 才返回 host（scroller
    // 已在本监听最顶部解析并早退）；返回 null 时唯一合法「滚 window」的表面是 in-app
    // 弹窗文档（整份文档即弹窗，且无 chrome.runtime）。普通网页上扩展 content script 有
    // chrome.runtime.id，滚轮不在弹窗内已在顶部放行原生滚动：否则整页会被
    // POPUP_WHEEL_PIXEL_FACTOR(0.48) 降速 + preventDefault 抢走原生滚动。
    e.preventDefault();
    // TODO-1387: carry the sub-pixel remainder across events; BUG-870: also reset
    // the device-class latch here so each new gesture is classified fresh. A
    // precision touchpad reports deltaMode=PIXEL with small fractional deltaY;
    // after the zoom divide each frame can be a fraction of a layout pixel.
    // scrollBy only moves whole (sub)pixels, so without the accumulator the
    // fraction was discarded every frame — preventDefault killed native scroll
    // while the popup advanced ~0px. Accumulate the fraction and emit only the
    // whole part, keeping the remainder for the next event. Reset the carry (and
    // the latch) on a surface switch or after an idle gap so a stale remainder can
    // never cause a delayed jump.
    const nowMs = performance.now();
    if (scroller !== _popupWheelResidualSurface ||
        (nowMs - _popupWheelResidualAt) > POPUP_WHEEL_RESIDUAL_IDLE_MS) {
        _popupWheelResidual = 0;
        _popupWheelResidualSurface = scroller;
        _popupWheelFineDevice = false;
    }
    _popupWheelResidualAt = nowMs;
    // BUG-870: the 0.48 downscale is tuned for a COARSE mouse notch (deltaMode
    // PIXEL, deltaY≈100-120 → visualStep≈48) so a notch does not jump a huge
    // chunk. A precision touchpad / hi-res wheel reports small pixel deltas;
    // applying the coarse-mouse factor to them makes scrolling unnaturally slow.
    // Classify per gesture: a small pixel-mode frame latches the stream as a fine
    // device (kept until the idle reset above, so an occasional large mid-fling
    // frame is not mis-tamed); fine devices scroll ~1:1 (factor 1.0, still divided
    // by zoom below). LINE/PAGE mode is always a classic mouse.
    const nonNotchWheelDelta =
        popupIsNonNotchWheelDelta(e.wheelDeltaY) ||
        popupIsNonNotchWheelDelta(e.wheelDeltaX);
    const fineFrame = e.deltaMode === 0 &&
        (absY < POPUP_WHEEL_MOUSE_NOTCH_PX || absX > 0 || nonNotchWheelDelta);
    if (fineFrame) { _popupWheelFineDevice = true; }
    const coarseMouseNotch = !_popupWheelFineDevice &&
        (e.deltaMode !== 0 || absY >= POPUP_WHEEL_MOUSE_NOTCH_PX);
    // BUG-1026: 用户可调「滚轮速度」倍率。in-app 由 popup_settings_injection 注入
    // window.__fushiPopupWheelSpeed；浏览器扩展经查词响应 theme 的 --fushi-wheel-speed
    // 由 content.js 设同名全局（content/popup 同隔离世界共享 window）。缺省/非法 → 1.0，
    // 与改前逐帧一致。倍率同乘粗鼠标(0.24)与触控板(1.0)，作为统一滚轮速度旋钮。
    const wheelSpeed = (typeof window.__fushiPopupWheelSpeed === 'number' &&
        isFinite(window.__fushiPopupWheelSpeed) && window.__fushiPopupWheelSpeed > 0)
        ? window.__fushiPopupWheelSpeed
        : 1;
    // BUG-2284: 墨水屏瞬时滚动——固定距离跳，不按 delta 比例连续滚。放在这里是因为
    // 它要复用上面已解析的 wheelSpeed（同一个「滚轮速度」旋钮同时缩放两种模式）与
    // scroller/deltaPx，且必须走在比例滚动的 factor/亚像素余量之前把事件吃掉。
    if (window.__fushiPopupInstantScroll) {
        if ((nowMs - _popupEinkWheelAt) < POPUP_EINK_WHEEL_COOLDOWN_MS) return;
        _popupEinkWheelAt = nowMs;
        _popupWheelResidual = 0; // 比例模式的余量在瞬时模式下无意义，切换回去也别延迟跳
        popupWheelEaseStop();
        const extent = popupEinkWheelExtent(scroller);
        const wheelFraction = popupEinkStepFraction(
            window.__fushiPopupInstantScrollWheelStep, POPUP_EINK_WHEEL_VIEWPORT_FRACTION);
        const jump = Math.max(
            POPUP_EINK_WHEEL_MIN_STEP,
            Math.min(extent, extent * wheelFraction * wheelSpeed));
        const step = Math.trunc(deltaPx < 0 ? -jump : jump);
        if (step === 0) return;
        if (scroller) { scroller.scrollBy({ top: step, behavior: 'auto' }); }
        else { window.scrollBy({ top: step, behavior: 'auto' }); }
        return;
    }
    const factor = (coarseMouseNotch
        ? POPUP_WHEEL_PIXEL_FACTOR
        : POPUP_WHEEL_TRACKPAD_FACTOR) * wheelSpeed;
    // Scale the notch, cap unusually large coarse-mouse deltas, then divide by
    // zoom so the on-screen step is zoom-independent. Latched fine devices
    // (touchpad / hi-res wheel) track finger travel 1:1 without the 120px notch cap.
    const rawVisualStep = deltaPx * factor;
    const visualStep = coarseMouseNotch
        ? popupClampWheelVisualStep(rawVisualStep)
        : rawVisualStep;
    // BUG-688: scroll the surface the wheel is actually over. Extension popup:
    // the shadow host is the scroll container (the ancestor walk above cannot
    // cross the shadow boundary, so it never absorbs there). In-app popup and
    // wheels over the host page: the window, exactly as before the shadow move.
    const layoutStep = visualStep / popupCurrentZoom(scroller);
    // BUG-2834: 粗滚轮一格缓动到位（同距离、只补插值）；其余设备逐帧 1:1，并把
    // 尚未走完的同表面缓动余量折回同步累加器，避免快滑首拍误入缓动后下一拍切换时丢行程。
    if (coarseMouseNotch) {
        popupWheelEaseBy(scroller, layoutStep);
        return;
    }
    if (_popupWheelEase && _popupWheelEase.surface === scroller) {
        const pending = _popupWheelEase.target - popupWheelEaseRead(scroller);
        if (Number.isFinite(pending)) {
            _popupWheelResidual += pending;
        }
    }
    popupWheelEaseStop();
    _popupWheelResidual += layoutStep;
    const step = Math.trunc(_popupWheelResidual);
    _popupWheelResidual -= step;
    if (step === 0) return; // sub-pixel this frame — carried to the next event
    if (scroller) { scroller.scrollBy({ top: step, behavior: 'auto' }); }
    else { window.scrollBy({ top: step, behavior: 'auto' }); }
};
if (typeof chrome !== 'undefined' && !!(chrome.runtime && chrome.runtime.id)) {
    // BUG-1078: 扩展 content script——绝不常驻 document。content.js 在弹窗 shadow host
    // 创建时把这个监听挂上去（{passive:false} 只作用于弹窗内滚轮）、销毁时卸载；弹窗
    // 不在场时宿主页 document 上没有任何非 passive wheel 监听，浏览器保留合成器快速
    // 滚动路径。
    window.__fushiPopupWheelListener = __fushiPopupWheelListener;
} else {
    // in-app 弹窗 WebView：整份文档就是弹窗，常驻 document 监听是正确行为（不变）。
    document.addEventListener('wheel', __fushiPopupWheelListener, { passive: false });
}

/* BUG-2415: 墨水屏「瞬时滚动」（app 设置 lookup.popup_instant_scroll）的**触摸**半边。
   BUG-2284 把 window.__fushiPopupInstantScroll 接进了 wheel 监听，但墨水屏设备
   （Android e-ink 阅读器）上根本没有滚轮——用户是用手指上下**滑**弹窗的，而那条路径
   此前 100% 走 WebView 原生滚动：逐帧连续位移 + 松手后的惯性 fling。设置文案承诺的正是
   「按固定距离瞬时跳动、无动画滚动（for e-ink screens）」，触摸路径不认这个开关 =
   在唯一真正的墨水屏输入方式上开关等于没接线（与 BUG-2284 ① 同一类空开关）。

   与滚轮同源但不同形：滚轮是离散 notch，可以「一格跳半屏」；手指是连续位移，同样按
   固定距离跳，但量化的是**手指行程**——每滑够一步就跳一步，即「量化的 1:1 跟手」。
   这样既保留方向反馈（与 _BodySwipeDismissDetector 跟手期刻意保留 Transform.translate
   同理，见 BUG-2283 备注），又把整段滑动的重绘从每帧一次压成每步一次，preventDefault
   再把松手惯性彻底掐掉——墨水屏上「松手后还要糊几秒」正是惯性拖出来的。

   接管判定放在 touchstart 一次定死，touchmove 里不再判轴：Chromium 只在某一帧
   touchmove 未被 preventDefault 时才会启动原生滚动，一旦启动，后续帧的 cancelable
   就变 false、再 preventDefault 也没用。若留一段「判轴死区」不拦截，Android 的
   ~8dp touch slop 恰好落在死区里，原生滚动会抢先起步 → 变成原生滚动与瞬跳同时位移。
   所以要么从第一帧就拿下整轮手势，要么整轮不碰。

   整轮不碰的三个豁免（都在 touchstart 判）：多指（缩放/系统手势）、已有选区（选区手柄
   拖动也是 touchmove，拦了就拖不动手柄，嵌套查词要靠它选词）、以及手指落在**真正横向
   溢出**的祖先上（.expression-scroll / .gloss-image-scroll / .gloss-sc-table-container，
   见 popup.css）——拿下整轮会连它们的横滚一起掐掉。判据是实际溢出而非 CSS 声明，所以
   短词头那种没溢出的 .expression-scroll 不会误触发豁免。

   只在 in-app 弹窗挂载：扩展镜像里 popup.js 与宿主页共用 document，非 passive 的
   touchmove 会掐掉宿主页整页的合成器快速滚动路径（wheel 那条为此专门只挂 shadow
   host，见 BUG-1078），而墨水屏场景是 app 内弹窗，扩展侧没有这个需求。三镜像仍逐字节
   一致（TODO-1267 parity guard），差别只在运行期分支。 */
const POPUP_EINK_TOUCH_VIEWPORT_FRACTION = 0.25; // 一步跳 1/4 屏
const POPUP_EINK_TOUCH_MIN_STEP = 24;            // 视口异常小时的下限（布局 px）
// 防御性上限：一帧内最多补几步。正常一帧手指走不了几步，这个上限只为杜绝异常输入
// （极端 zoom / 视口塌成 0）下的死循环。
const POPUP_EINK_TOUCH_MAX_STEPS_PER_MOVE = 20;
let _popupEinkTouchId = null;
let _popupEinkTouchScroller = null;
let _popupEinkTouchAnchorY = 0;

function __fushiPopupEinkTouchReset() {
    _popupEinkTouchId = null;
    _popupEinkTouchScroller = null;
}

// 一步的距离：被滚表面视口高度 × FRACTION，夹在 [MIN_STEP, 一屏] 内（永不一步跳过整屏
// 内容）。复用滚轮那条的 extent 解析——zoom → 布局 px 的换算已经在里面。
function popupEinkTouchStep(scroller) {
    const extent = popupEinkWheelExtent(scroller);
    const touchFraction = popupEinkStepFraction(
        window.__fushiPopupInstantScrollTouchStep, POPUP_EINK_TOUCH_VIEWPORT_FRACTION);
    return Math.max(
        POPUP_EINK_TOUCH_MIN_STEP,
        Math.min(extent, extent * touchFraction));
}

// 从触点向上找**真正横向溢出**的祖先（不是只看 CSS 声明）。找到 → 本轮不接管。
function __fushiPopupEinkTouchHasHorizontalScroll(node) {
    let el = node;
    let hops = 0;
    while (el && el.nodeType === 1 && hops < 32) {
        if (el.scrollWidth > el.clientWidth + 1) {
            let overflowX = '';
            try {
                overflowX = (window.getComputedStyle(el) || {}).overflowX || '';
            } catch (_) { overflowX = ''; }
            if (overflowX === 'auto' || overflowX === 'scroll') return true;
        }
        el = el.parentElement || (el.parentNode && el.parentNode.host) || null;
        hops++;
    }
    return false;
}

function __fushiPopupEinkTouchStart(e) {
    __fushiPopupEinkTouchReset();
    if (!window.__fushiPopupInstantScroll) return;
    if (!__fushiEventInsidePopup(e)) return;
    if (!e.touches || e.touches.length !== 1) return;
    try {
        const sel = __fushiSel();
        if (sel && !sel.isCollapsed) return;
    } catch (_) { /* 读不到选区就按「无选区」走，最坏是拦了一次手柄拖动 */ }
    if (__fushiPopupEinkTouchHasHorizontalScroll(__fushiEventTarget(e))) return;
    const t = e.touches[0];
    _popupEinkTouchId = t.identifier;
    _popupEinkTouchScroller = __fushiWheelScroller(e);
    _popupEinkTouchAnchorY = t.clientY;
}

function __fushiPopupEinkTouchMove(e) {
    if (_popupEinkTouchId === null) return;
    if (!window.__fushiPopupInstantScroll) { __fushiPopupEinkTouchReset(); return; }
    // 中途落下第二根指针：本轮永久失效（不能把剩余指针重新解释成新的一次纵滑，
    // 与 _BodySwipeDismissDetector 的 BUG-1242 同一条纪律）。
    if (!e.touches || e.touches.length !== 1) { __fushiPopupEinkTouchReset(); return; }
    const t = e.touches[0];
    if (t.identifier !== _popupEinkTouchId) { __fushiPopupEinkTouchReset(); return; }
    // 已经不可取消 = 原生滚动已起步（理论上进不来，touchstart 已拿下整轮）。此时再跳
    // 会和原生一起双倍位移，直接弃掉本轮。
    if (e.cancelable === false) { __fushiPopupEinkTouchReset(); return; }
    e.preventDefault();
    const step = popupEinkTouchStep(_popupEinkTouchScroller);
    if (!(step > 0)) return;
    // 手指上滑（clientY 变小）→ 正 → 内容下滚，与原生方向一致。
    let travel = _popupEinkTouchAnchorY - t.clientY;
    let guard = 0;
    while (Math.abs(travel) >= step && guard < POPUP_EINK_TOUCH_MAX_STEPS_PER_MOVE) {
        const dir = travel > 0 ? 1 : -1;
        const jump = Math.trunc(dir * step);
        if (jump === 0) break;
        if (_popupEinkTouchScroller) {
            _popupEinkTouchScroller.scrollBy({ top: jump, behavior: 'auto' });
        } else {
            window.scrollBy({ top: jump, behavior: 'auto' });
        }
        // 锚点跟着走一步：手指要再滑满一步才触发下一跳（这就是 1:1 量化）。
        _popupEinkTouchAnchorY -= dir * step;
        travel -= dir * step;
        guard++;
    }
}

if (typeof chrome !== 'undefined' && !!(chrome.runtime && chrome.runtime.id)) {
    // 扩展镜像：不挂（理由见上方块注释）。留空分支是为了让三镜像逐字节一致时，
    // 「扩展侧刻意不挂」这条决定在代码里看得见，而不是靠读注释推断。
} else {
    // in-app 弹窗 WebView：整份文档就是弹窗。touchmove 必须 passive:false，否则
    // preventDefault 无效、惯性照旧（这正是 BUG-2415 要掐的东西）。
    document.addEventListener('touchstart', __fushiPopupEinkTouchStart, { passive: true });
    document.addEventListener('touchend', __fushiPopupEinkTouchReset, { passive: true });
    document.addEventListener('touchcancel', __fushiPopupEinkTouchReset, { passive: true });
    __fushiInstallPopupEinkTouchMoveGate();
}

/* BUG-2877: 非 passive 的 touchmove 只在瞬时滚动开着时才挂。
   document 级 touchmove 一旦显式 passive:false，Chromium「document 级触摸监听默认
   passive」的干预就不生效：每次起滑都要等主线程跑完 JS 应答，合成器才肯开始滚动。
   BUG-2415 把它常驻挂上，而瞬时滚动默认是关的——关着时 move 回调第一行就 return，
   却让所有用户的词典滑动都背上主线程往返：弹窗滚动期间主线程本来就在解码图片、跑
   词条状态探测、重排 masonry，弱 CPU 的手机（墨水屏机型尤甚）上滑动跟不住手、惯性
   被吞（HiBreak 真机：主线程忙 1.2 s 时同一次滑动 901px → 473px）。
   开关由 popup_settings_injection 运行期写 window.__fushiPopupInstantScroll，可能晚于
   本文件执行、也会随设置变更重写，所以把它改成访问器属性：每次写入同步挂/卸。 */
function __fushiInstallPopupEinkTouchMoveGate() {
    let instantScroll = window.__fushiPopupInstantScroll;
    let attached = false;
    const sync = () => {
        const want = !!instantScroll;
        if (want === attached) return;
        attached = want;
        if (want) {
            document.addEventListener('touchmove', __fushiPopupEinkTouchMove, { passive: false });
        } else {
            document.removeEventListener('touchmove', __fushiPopupEinkTouchMove, { passive: false });
            __fushiPopupEinkTouchReset();
        }
    };
    Object.defineProperty(window, '__fushiPopupInstantScroll', {
        configurable: true,
        enumerable: true,
        get() { return instantScroll; },
        set(value) { instantScroll = value; sync(); },
    });
    sync();
}


let _popupMouseDownPos = null;
function __fushiPopupMouseDown(e) {
    if (!__fushiEventInsidePopup(e)) return;
    _popupMouseDownPos = { x: e.clientX, y: e.clientY };
}

// BUG-767：MDX 词典条目里的交叉引用（類義語 等）是原始 HTML
// `<a href="entry://词（読み）">词</a>`，经 innerHTML 注入到 .glossary-content
// （renderContent → rewriteDictLinks，dict-media.js 只重写 <link>/<img>，不碰 <a>）。
// 它既没有结构化内容链接那套 onclick（preventDefault + onLinkClick 重查，见
// renderStructuredContent），结果 WebView 也没有装 shouldOverrideUrlLoading 导航拦截、
// 未注册 entry:// scheme。裸点击 → 浏览器对结果框架发起默认导航到无法解析的 entry:// URL →
// 主框架离开 popup.html、已渲染词条 DOM 全被销毁 → 内容区空白（只剩 Flutter 画的页头）。
// 统一在此拦下 glossary 内锚点：先 preventDefault（根因——绝不让结果框架被导走），外链交给
// openExternalLink，发音媒体节点忽略，其余内部交叉引用用可见词头 textContent 作查询词转成
// onLinkClick 重查（与结构化内容链接、app 的干净词头索引一致）。抽成具名函数便于 test/js
// jsdom 行为测试直接执行判据。
// BUG-2456：词典正文里链接的「可见基字文本」——拿来当查询词时必须剥掉振假名。
//
// 交叉引用（明鏡逆引き列出的惯用句、MDX 類義語 等）多半带 <ruby>：
//   <a><ruby>足<rt>あし</rt></ruby>が<ruby>棒<rt>ぼう</rt></ruby>になる</a>
// 裸 textContent 把读音一起拼进来 → 「足あしが棒ぼうになる」。Dart 侧 searchDictionary
// 是从串首由长到短的**前缀扫描**（scan_candidates 只产出前缀），这串能命中的最长前缀
// 只剩首字「足」→ 单字查询 → 汉字卡。这就是用户报的「惯用句开头是汉字就进不去、
// 被重定向到那个汉字」；开头是假名的链接读音跟在后面的汉字后，前缀恰好还能多命中
// 一段，才显得时好时坏。postProcessRuby 还会给每个 rt 克隆一份 .ruby-reserve
// （aria-hidden 占位孪生体），textContent 里读音其实是双份。
//
// 过滤集与 wrapExpressionInlineKanji 的 walker 一致：rt / rp / .ruby-rt / .ruby-reserve
// 一律不收，只拼基字文本节点；空白折叠成单个空格后 trim（拉丁词典的多词链接仍保留
// 词间空格）。故意用 childNodes 递归而不用 TreeWalker：结构化内容链接与 MDX 锚点两条
// 路径共用，且能在无 TreeWalker 的极简 DOM 桩里执行（fushi/test/pages 的 node 行为测试）。
function linkVisibleBaseText(root) {
    if (!root) return '';
    let out = '';
    const walk = (node) => {
        if (node.nodeType === Node.TEXT_NODE) {
            out += node.textContent || '';
            return;
        }
        if (node.nodeType !== Node.ELEMENT_NODE) return;
        if (node.tagName === 'RT' || node.tagName === 'RP') return;
        const cls = node.classList;
        if (cls && (cls.contains('ruby-rt') || cls.contains('ruby-reserve'))) return;
        for (const child of node.childNodes) walk(child);
    };
    walk(root);
    return out.replace(/\s+/g, ' ').trim();
}

// 用户反馈（10-09）：拖选复制释义时把振假名一起带出来（「折檻せっかん」），Yomitan /
// Hoshi 都只复制基字。CSS 已让注音不可选（popup.css .ruby-rt / rt / rp user-select:none），
// 但各引擎对「选区跨过 user-select:none 节点时序列化要不要带上它」并不一致，所以复制
// 与宿主取选区文本（右键「复制 / 搜索」走 evaluateJavascript）都改由这里出文本：克隆
// 选区片段，剔掉 rt / rp / .ruby-rt / .ruby-reserve 再取文本——与 linkVisibleBaseText
// 同一套过滤集。选区不碰任何注音时与 String(selection) 逐字相同。
function __fushiSelectionPlainText(selection) {
    const sel = selection || __fushiSel();
    if (!sel || !sel.rangeCount) return '';
    const raw = String(sel);
    let out = '';
    let touchedRuby = false;
    for (let i = 0; i < sel.rangeCount; i++) {
        const frag = sel.getRangeAt(i).cloneContents();
        frag.querySelectorAll('rt, rp, .ruby-rt, .ruby-reserve').forEach((n) => {
            touchedRuby = true;
            n.remove();
        });
        out += frag.textContent || '';
    }
    return touchedRuby ? out : raw;
}
if (typeof window !== 'undefined') window.__fushiSelectionPlainText = __fushiSelectionPlainText;
if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
    document.addEventListener('copy', (event) => {
        const sel = __fushiSel();
        if (!sel || !sel.rangeCount || !event.clipboardData) return;
        const text = __fushiSelectionPlainText(sel);
        if (text === String(sel)) return; // 没碰注音：交给浏览器原生复制（保留富文本）
        event.clipboardData.setData('text/plain', text);
        event.preventDefault();
    });
}

// 把 element 内纵坐标 offsetY 处滚到它所在滚动容器的可视区顶端。弹窗的滚动容器因宿主而异
// （app 内是文档本身，扩展里是 shadow root 下的内层容器），所以沿祖先找第一个真能滚的。
function scrollPopupToElementOffset(element, offsetY) {
    let container = element.parentElement;
    while (container && container !== document.body && container !== document.documentElement) {
        const overflowY = getComputedStyle(container).overflowY;
        if ((overflowY === 'auto' || overflowY === 'scroll') &&
            container.scrollHeight > container.clientHeight) break;
        container = container.parentElement;
    }
    const scroller = container && container !== document.body && container !== document.documentElement
        ? container : (document.scrollingElement || document.documentElement);
    // 落点让到吸顶的词条头下面。
    const viewportTop = scroller === __fushiPopupScroller()
        ? __fushiStickyLine()
        : (scroller === (document.scrollingElement || document.documentElement)
            ? 0 : scroller.getBoundingClientRect().top);
    __fushiBeginReadingJump();
    // offsetY 是 element 自己的 px，滚动量是滚动容器自己的 px；两边都可能带缩放。
    const onDocument = scroller === (document.scrollingElement || document.documentElement);
    const delta = element.getBoundingClientRect().top + offsetY * __fushiElementScale(element) - viewportTop;
    scroller.scrollTop += onDocument ? delta : delta / __fushiElementScale(scroller);
    __fushiAnchorJumpTarget(element);
}

// MDX 的页内跳转：`#id`，以及 MDict 约定的 `entry://#id`（= 当前词条内的锚点）。返回解码后
// 的 id；不是页内跳转返回 null。`entry://word#id` 指向另一个词条，仍按交叉引用回查。
function dictFragmentOf(href) {
    const match = /^(?:entry:\/\/)?#(.+)$/i.exec(href);
    if (!match) return null;
    try { return decodeURIComponent(match[1]); } catch (_) { return match[1]; }
}

// MDX 指名记录的链接：`entry://<键>[#锚]`（MDict）与 `bword://<键>`（GoldenDict 惯例）。返回
// `{ key, fragment }`（都已解码）；页内跳转（`entry://#id`）、空键、别的链接返回 null。
function dictEntryLinkTarget(href) {
    const match = /^(?:entry|bword):\/\/([^#]*)(?:#([\s\S]*))?$/i.exec(`${href || ''}`.trim());
    if (!match) return null;
    const decode = (value) => {
        try { return decodeURIComponent(value); } catch (_) { return value; }
    };
    const key = decode(match[1]).trim();
    if (!key) return null;
    return { key, fragment: match[2] ? decode(match[2]) : '' };
}

function handleGlossaryAnchorClick(event, anchor) {
    event.preventDefault();
    const href = (anchor.getAttribute('href') || '').trim();
    const fragment = dictFragmentOf(href);
    if (fragment !== null) {
        // OALD 的「Idioms」「Phrasal verbs」跳转等：在本词典块里滚到目标，不拿链接文字去查词
        // （此前会查成「Idioms」这个词）。同一弹窗里多张词条卡可能各有一份同名 id，只在被点
        // 的这一块里找；找不到就什么也不做。
        const scope = anchor.closest('[data-dictionary]') || anchor.closest('.glossary-content');
        const escaped = typeof CSS !== 'undefined' && CSS.escape ? CSS.escape(fragment)
            : fragment.replace(/["\\]/g, '\\$&');
        const jumpTo = scope
            ? scope.querySelector(`[id="${escaped}"], [name="${escaped}"]`)
            : null;
        if (jumpTo && !__fushiArticleRevealElement(jumpTo)) scrollPopupToElementOffset(jumpTo, 0);
        return;
    }
    if (/^https?:\/\//i.test(href)) {
        openExternalLink(href);
        return;
    }
    if (/^sound:/i.test(href)) {
        // BUG-1261：词典发音媒体节点（sound://xxx）。不是查词目标；导航已被阻止，
        // 改走与 <img>/gaiji 完全相同的词典媒体字节通道播放：剥掉 sound: 前缀后交给
        // rewriteDictionaryMediaPath（app 内 → image:// 自定义 scheme，四个宿主表面
        // 均已注册；浏览器扩展 → 带 token 的 /api/media/dictionary HTTP 端点），
        // 再用 playWordAudio 播（与单词 ♪ 同一入口：音量/interrupt 语义一致；Android 主引擎上
        // 同样经 playWordAudioNative 交宿主原生播放器，宿主按 image:// 取词典媒体字节，
        // 不申请音频焦点、与 ♪ 互相打断而不叠播——BUG-3311）。
        // dictName 取最近的 [data-dictionary] 容器（MDX 释义 wrapper 3052 行必设）。
        const dictNode = anchor.closest('[data-dictionary]');
        const soundDict = dictNode ? dictNode.getAttribute('data-dictionary') : '';
        const soundPath = href.replace(/^sound:\/*/i, '');
        if (soundDict && soundPath) {
            const soundUrl = rewriteDictionaryMediaPath(soundPath, soundDict);
            if (soundUrl) playWordAudio(soundUrl);
        }
        return;
    }
    // MDX 的 entry://<键>（与 GoldenDict 的 bword://<键>）指名的是记录的键：按键回查
    // （BUG-6136；GoldenDict 把它当成对这个词的查询）。键带锚、而锚就在被点的这一块
    // 释义里时是页内跳转（词条自己的语义索引链接 `entry://本条#D001`）。
    const target = dictEntryLinkTarget(href);
    if (target && target.fragment) {
        const scope = anchor.closest('[data-dictionary]') || anchor.closest('.glossary-content');
        const escaped = typeof CSS !== 'undefined' && CSS.escape ? CSS.escape(target.fragment)
            : target.fragment.replace(/["\\]/g, '\\$&');
        const jumpTo = scope ? scope.querySelector(`[id="${escaped}"], [name="${escaped}"]`) : null;
        if (jumpTo) {
            // 竖排整条阅读里横向定位（与上面 #id 的页内跳转同一判据）。
            if (!__fushiArticleRevealElement(jumpTo)) scrollPopupToElementOffset(jumpTo, 0);
            return;
        }
    }
    // 其余链接（相对 href 等）仍用可见基字文本，不取振假名（BUG-2456，见 linkVisibleBaseText）。
    const query = target ? target.key : linkVisibleBaseText(anchor);
    // 词典翻阅：交原始 href（可见基字文本作退路：键在本词典里解不出时按它查词）给宿主
    // 按键路由（spec §6.2）。
    if (__fushiArticleState() && href) {
        __fushiPopupBridge.callHandler('onEntryLink', href, linkVisibleBaseText(anchor), __fushiLinkRect(anchor));
        return;
    }
    if (!query) return;
    __fushiPopupBridge.callHandler('onLinkClick', query, __fushiLinkRect(anchor));
}

function __fushiPopupClick(e) {
    if (!__fushiEventInsidePopup(e)) return;
    if (_popupMouseDownPos) {
        const dx = e.clientX - _popupMouseDownPos.x;
        const dy = e.clientY - _popupMouseDownPos.y;
        _popupMouseDownPos = null;
        if (dx * dx + dy * dy > 25) {
            return;
        }
    }

    // 从粘顶标题开合一本词典是在读到一半时腾地方：另一列正选着的字留着（qm9Vw-nIXh）。
    if (e.__fushiStuckHeaderToggled) return;

    const sel = __fushiSel();
    if (sel && sel.toString().length > 0) {
        sel.removeAllRanges();
        return;
    }

    const _t0 = __fushiEventTarget(e); const target = _t0?.nodeType === Node.TEXT_NODE ? _t0.parentElement : _t0;
    // 弹窗尺寸拖拽把手（浏览器扩展 Phase D）是宿主页 body 顶层兄弟 #fushi-popup-resize-grip，
    // 不在任何弹窗内部选择器内，点/拖它会落到本函数末尾的 tapOutside 关窗（用户报「拖动关窗」）。
    // 这里显式豁免：点/拖把手绝不关窗。app 内弹窗文档里无此元素，closest 永不命中 → no-op。
    if (target?.closest?.('#fushi-popup-resize-grip')) return;
    // 源文本条（应用外覆盖窗根卡）的字自带点字处理；条的留白同样不是「卡片外」。
    if (target?.closest('.fushi-source-strip')) return;
    // TODO-1189：词条头那一行的按钮（发音 / 制卡 / 收藏 / ⋯ / 关闭……）绝不落到关窗路径——父卡片上
    // 点它们曾落进下面的 .entry 分支，__hasChildPopup 为真时误关子弹窗。没有词头的那一行同理。
    if (target?.closest('.entry-header button') || target?.closest('.entry-header.is-bare') ||
        target?.closest('.fushi-audio-menu')) return;
    // BUG-2041：语法说明浮层的钉住态是可交互的（选中复制 / 关闭按钮），且它挂在
    // __fushiOverlayParent() 顶层、**不在 .entry 内**——不豁免就会一路落到本函数末尾
    // 的 tapOutside，点说明正文直接关掉整个查词窗。被它取代的旧 `.overlay` 卡片同样
    // 是顶层节点，当年正是这个毛病。
    if (target?.closest('.grammar-tooltip')) return;
    if (target?.closest('summary')) return;
    // 可点词查词的文本节点：词典释义正文 .glossary-content，以及汉字卡片的读音/stats
    // 值（.kanji-card-value）与释义（.kanji-card-meanings）。汉字卡片正文与释义正文
    // 同语义（点哪个字从哪个字扫词），selection.js 本就不分容器；此前它们落到下面的
    // .kanji-card-section 卡片分支裸 return，点了没反应。大字 .kanji-card-char 自带
    // onLinkClick + stopPropagation，不经这里。
    if (target?.closest('.glossary-content, .kanji-card-value, .kanji-card-meanings')) {
        // BUG-767：glossary 内的锚点（MDX 原始 HTML 交叉引用/外链/发音）统一走
        // handleGlossaryAnchorClick——preventDefault 阻止默认导航（否则结果框架被导走→白屏），
        // 内部引用转 onLinkClick 重查。结构化内容链接自带 onclick + stopPropagation，永不冒泡到此。
        const glossaryAnchor = target?.closest('a[href]');
        if (glossaryAnchor) {
            handleGlossaryAnchorClick(e, glossaryAnchor);
            return;
        }
        // TODO-869 收尾：词典释义正文（.glossary-content）是父卡片占面积最大的可点
        // 区，也是用户说的「词典部分」。若本层有子弹窗（__hasChildPopup，宿主据
        // index < entries.length-1 注入），点正文应先关掉后代层（dismissDescendantsOf），
        // 与点卡片留白/背景同语义——否则点父窗正文只选词、子窗永远关不掉（用户原始
        // 症状）。叶子层（__hasChildPopup falsy）仍选词，TODO-859 不回归。
        if (window.__hasChildPopup) {
            __fushiPopupBridge.callHandler('tapOutside');
            return;
        }
        if (!fushiHasBridge('textSelected')) return;
        window.fushiSelection?.selectText(e.clientX, e.clientY, FUSHI_POPUP_SCAN_TEXT_MAX_LEN);
        return;
    }
    // TODO-859 方案1：用「点击是否落在某张词条卡片内」的正向判定取代旧黑名单。旧逻辑
    // 列举 .entry-header/.entry-tags/.glossary-group/.category-section「之外才发
    // tapOutside」，但词条卡片(.entry)内还有这些选择器都覆盖不到的留白——li 外边距、
    // category-body padding、词条之间、kanji-card-section、单义项的无 class wrapper——
    // 点这些留白既不选词(上面 .glossary-content 分支只命中文字本体)也不发 tapOutside，
    // 成了「关不掉子弹窗」的死区，用户得往父弹窗上面的真空白带才能关。
    //
    // 方案1语义：词条卡片区域(卡片本体文字+其留白)一律保留本层(点文字走上面的选词
    // 分支)，只有点到所有卡片之外的纯弹窗背景(body/no-results 占位)才发 tapOutside 关
    // 后代。卡片根=.entry(词条卡片) 或 .kanji-card-section(汉字卡片容器)。汉字卡片真正
    // 的顶层根是 buildKanjiCards 建的 .kanji-card-section，.kanji-card 只是它的子节点；
    // 用 .kanji-card 会漏掉「两张 kanji-card 之间的 4px 间隙」和「section 自身的上下外
    // 边距」——点这些留白两个 closest 都不命中→落 tapOutside 关子窗=死区对汉字卡复发。
    // 改判 .kanji-card-section 才能覆盖卡间留白 + section 外边距。
    if (target?.closest('.entry') || target?.closest('.kanji-card-section')) {
        // TODO-869：点卡片本体留白本应保留本层（TODO-859 语义）。但若本层有子弹窗
        // （__hasChildPopup，宿主据 index < entries.length-1 注入），点卡片区也得发
        // tapOutside 让宿主关掉后代层（dismissDescendantsOf）——否则父窗点卡片关不掉子
        // 窗（卡片占父弹窗绝大面积）。叶子层 __hasChildPopup falsy → 仍裸 return 保持
        // 859 不回归。点文字本体走上面 .glossary-content 选词分支，不经这里。
        if (window.__hasChildPopup) {
            __fushiPopupBridge.callHandler('tapOutside');
        }
        return;
    }
    __fushiPopupBridge.callHandler('tapOutside');
}

// BUG-5485：弹窗内嵌套取词交给宿主的文本上限，不是扫描窗口（窗口由引擎按「扫描长度」设置切）。
// 与 app 阅读器 / 内置浏览器 / 浏览器扩展页面取词同为 400；旧值 20 会截断更长的英文词，
// 也让调到 20 以上的扫描长度在嵌套层不生效。
const FUSHI_POPUP_SCAN_TEXT_MAX_LEN = 400;
var _popupShiftLastX = -1, _popupShiftLastY = -1;
// 弹窗内悬停扫描延迟（反馈 r4tpeIzVuD，与网页侧反馈 L4Vhk0hOjM 同一个设置）：浏览器扩展各 realm
// 注入 __fushiScanDelayMs（content.js / side-panel.js / nested-popup.js，判据 = 各自的
// fushiEffectiveScanDelay：只在触发键 none 时取 storage.scanDelay，其余 0）。> 0 时指针停稳这么久
// 不再动才按最后坐标扫，期间每次 mousemove 重新计时；松开触发键 / 指针离开弹窗作废。
// app 内没有这个钩子 = 0，立即扫（旧行为）。
var _popupScanDelayTimer = null;
function __fushiPopupScanDelayMs() {
    if (typeof window.__fushiScanDelayMs !== 'function') return 0;
    var ms = Number(window.__fushiScanDelayMs());
    return isFinite(ms) && ms > 0 ? ms : 0;
}
function __fushiPopupCancelScanDelay() {
    if (_popupScanDelayTimer === null) return;
    clearTimeout(_popupScanDelayTimer);
    _popupScanDelayTimer = null;
}
function __fushiPopupScanAt(x, y) {
    var dx = x - _popupShiftLastX, dy = y - _popupShiftLastY;
    if (dx * dx + dy * dy < 64) return;
    _popupShiftLastX = x; _popupShiftLastY = y;
    if (window.fushiSelection && fushiHasBridge('textSelected')) {
        window.fushiSelection.selectText(x, y, FUSHI_POPUP_SCAN_TEXT_MAX_LEN);
    }
}
function __fushiPopupMouseMove(e) {
    if (!__fushiEventInsidePopup(e)) return;
    // 源文本条上的 Shift 悬停由条自己换起点重查，不当成正文取词压嵌套子卡。
    if (__fushiInSourceStrip(e)) { __fushiPopupCancelScanDelay(); return; }
    // 浏览器扩展里查词触发键可配置（content.js 注入 __fushiScanModifierHeld，反馈 ulS75hVkAK）；
    // app 内没有这个钩子，仍是 Shift。
    var scanHeld = typeof window.__fushiScanModifierHeld === 'function'
        ? window.__fushiScanModifierHeld(e) : e.shiftKey;
    if (!scanHeld) { _popupShiftLastX = -1; _popupShiftLastY = -1; __fushiPopupCancelScanDelay(); return; }
    var delay = __fushiPopupScanDelayMs();
    __fushiPopupCancelScanDelay();
    if (delay > 0) {
        var x = e.clientX, y = e.clientY;
        // HBK-AUDIT-231：排着的扫描与「排它那一刻的弹窗 + 设置」绑定，到点先核对再扫。
        // 只捕获坐标的话，Esc 关窗（宿主清 __fushiRoot、推进 _renderGeneration，不派 mouseout）、
        // 换词重渲染、或热切换触发键 / 延迟之后计时照样触发，selectText 落到宿主网页的选区
        // 或新开的弹窗上。三项任一变了 = 这次扫描所属的弹窗 / 设置已不存在，作废。
        var root = window.__fushiRoot || null;
        var generation = window._renderGeneration;
        _popupScanDelayTimer = setTimeout(function() {
            _popupScanDelayTimer = null;
            if ((window.__fushiRoot || null) !== root) return;
            if (window._renderGeneration !== generation) return;
            if (__fushiPopupScanDelayMs() !== delay) return;
            __fushiPopupScanAt(x, y);
        }, delay);
        return;
    }
    __fushiPopupScanAt(e.clientX, e.clientY);
}
// 指针离开弹窗（去了网页 / 窗口外）：作废排着的延迟扫描，不替已不在弹窗上的指针查词。
// relatedTarget 仍在弹窗树内 = 只是在弹窗里换了元素，不动。
function __fushiPopupMouseOut(root, e) {
    var to = e && e.relatedTarget;
    if (to && typeof root.contains === 'function' && root.contains(to)) return;
    __fushiPopupCancelScanDelay();
}

// 扩展与播放器共享 document，必须在 ShadowRoot 内完成正文取词和交叉引用处理，
// 再截住冒泡；到 document 才拦截时，站点监听可能已把视频恢复播放并关闭查词窗。
// App WebView 仍由 document 委托；每个新建的扩展 ShadowRoot 单独绑定一次。
var __fushiPopupInteractionRoots = new WeakSet();
window.__fushiBindPopupInteractions = function(root) {
    if (!root || __fushiPopupInteractionRoots.has(root)) return;
    __fushiPopupInteractionRoots.add(root);
    const handlers = {
        mousedown: __fushiPopupMouseDown,
        click: __fushiPopupClick,
        mousemove: __fushiPopupMouseMove,
    };
    Object.keys(handlers).forEach(function(type) {
        root.addEventListener(type, function(event) {
            if (root !== document) event.stopPropagation();
            handlers[type](event);
        }, type === 'mousemove' ? { passive: true } : false);
    });
    // mouseout 只用来撤延迟扫描，不截冒泡（网页自己的 mouseout 逻辑照常收到）。
    root.addEventListener('mouseout', function(event) {
        __fushiPopupMouseOut(root, event);
    }, { passive: true });
};
if (!(typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.id)) {
    window.__fushiBindPopupInteractions(document);
} else if (window.__fushiRoot) {
    window.__fushiBindPopupInteractions(window.__fushiRoot);
}

// Niratan 对齐（2026-08-23）— 滚动条静止隐形、滚动时浮现。popup.css 的
// ::-webkit-scrollbar-thumb 静止透明，靠 :hover 或 .popup-scroll-active 显形；
// hover 只覆盖桌面鼠标，这里补触屏/键盘滚动：任意滚动事件给根节点 + body +
// 事件目标挂 .popup-scroll-active，900ms 无滚动后整体清除（与 Niratan
// setPopupScrollIndicatorActive 同法同参）。capture:true 才收得到内部滚动容器
// （.grammar-tooltip / .expression-scroll 等）的 scroll（scroll 不冒泡）。
var __fushiPopupScrollIndicatorTimer = 0;
var __fushiPopupScrollIndicatorLastArm = 0;
var __fushiPopupScrollIndicatorTargets = new Set();
document.addEventListener('scroll', function (event) {
    var root = document.documentElement;
    var body = document.body;
    var activeClass = 'popup-scroll-active';
    // 类已在时不重复 classList.add：DOMTokenList.add 即便类名已存在也会写属性并触发
    // MutationObserver 记录（见 popup_dark_retone_no_flash_test.js），144Hz 下每帧污染根样式。
    if (root && !root.classList.contains(activeClass)) {
        root.classList.add(activeClass);
    }
    if (body && !body.classList.contains(activeClass)) {
        body.classList.add(activeClass);
    }
    var scrollTarget = event.target && event.target.nodeType === Node.ELEMENT_NODE
        ? event.target
        : null;
    if (scrollTarget && scrollTarget !== root && scrollTarget !== body &&
        scrollTarget.classList && !scrollTarget.classList.contains(activeClass)) {
        scrollTarget.classList.add(activeClass);
        __fushiPopupScrollIndicatorTargets.add(scrollTarget);
    }
    var now = typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now();
    if (__fushiPopupScrollIndicatorTimer && (now - __fushiPopupScrollIndicatorLastArm) < 180) {
        return;
    }
    __fushiPopupScrollIndicatorLastArm = now;
    if (__fushiPopupScrollIndicatorTimer) {
        clearTimeout(__fushiPopupScrollIndicatorTimer);
    }
    __fushiPopupScrollIndicatorTimer = setTimeout(function () {
        __fushiPopupScrollIndicatorTimer = 0;
        if (root) root.classList.remove(activeClass);
        if (body) body.classList.remove(activeClass);
        __fushiPopupScrollIndicatorTargets.forEach(function (element) {
            if (element && element.classList) {
                element.classList.remove(activeClass);
            }
        });
        __fushiPopupScrollIndicatorTargets.clear();
    }, 900);
}, { passive: true, capture: true });

