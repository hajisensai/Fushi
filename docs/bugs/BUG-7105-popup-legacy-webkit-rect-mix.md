## BUG-7105 · 弹窗里多处把旧 WebKit 的元素框直接和视口坐标混用；扩展里 MDX 页内跳转滚的是网页
- **报告**：2027-01-02（审查 #6399 时发现）
- **真实性**：✅ 真 bug，真 Chrome 里按旧 WebKit 规则替换 `getBoundingClientRect` 复现。
  - macOS / iOS 26.3 及更早的 WebKit 报的元素框除过 CSS zoom（BUG-4753）。弹窗只有一部分调用走 `__fushiClientRect` 换算，其余 50 处直接用原始框：MDX 页内跳转（`tools/popup/src/70-interactions.js` `scrollPopupToElementOffset`）、点词头嵌套查词交给宿主的锚点、图片像素命中、波形拖选、「⋯」菜单跟随、搜索命中滚动等，缩放不是 100% 时都会偏。
  - 同一个 `scrollPopupToElementOffset` 沿 `parentElement` 找滚动容器，跨不过 shadow 边界：浏览器扩展里找到的是网页文档，页内跳转滚的是网页，弹窗不动。所有引擎都一样。
- **[x] ① 已修复** — 量框只留 `__fushiClientRect` / `__fushiClientRangeRect` 两个出口，全部调用改走它们；换算里的滚动量取节点自己那个文档的。滚动容器的查找跨过 shadow 边界。
- **[x] ② 已有自动化测试** — `fushi/test/dictionary/popup_sticky_header_hit_harness.mjs` 的 `legacy-webkit-jump-*`（文档宿主与扩展 shadow 宿主各一档，去掉修复即红）；`tools/popup/build-popup.test.mjs`「弹窗只经客户区换算的出口量元素框」守住不再新增原始调用。
- **备注**：换算本身是旧系统的兼容层，清理条件见 `fushi/assets/popup/selection.js` `clientRectsZoomed`。没有在旧系统真机上复测。
