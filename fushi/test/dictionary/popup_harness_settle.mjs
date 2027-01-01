// 弹窗脚本共用的「画完了」判据，页面里的一段函数声明：`await popupSettled(root, count)`。
//
// `_renderInProgress` 落回 false 只说明尾批词条建完了。它们先按预估高度占位（content-visibility +
// contain-intrinsic-size），浏览器空闲时才逐个换成真实高度（popup.js __fushiWarmLazyContent）。机器忙
// 时这一步可以晚到几百毫秒以后，只睡固定时间就量，前后两次量到的正文高度会不一样。
export const HARNESS_POPUP_SETTLED = `
const popupSettled = async (root, count) => {
  const wait = async (fn, what) => {
    for (let i = 0; i < 300; i++) { if (fn()) return; await new Promise((r) => setTimeout(r, 20)); }
    throw new Error('timeout: ' + what);
  };
  await wait(() => root().querySelectorAll('.entry').length === count && window._renderInProgress === false, 'render');
  await wait(() => !root().querySelector('.fushi-lazy-entry, .fushi-lazy-chunk'), 'lazy entries warmed up');
  // 换成真实高度后那次重铺排在下一帧。
  for (let i = 0; i < 3; i++) await new Promise((r) => window.requestAnimationFrame(r));
};`;
