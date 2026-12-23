## BUG-6392 · 查词弹窗补齐大词条时重复计算样式与排版
- **报告**：2026-12-23（用户：「为什么这么慢查词不是毫秒级别的吗」「看看能不能优化一下」）
- **真实性**：✅ 真 bug。引擎查词 3～19 ms，时间花在 `fushi/assets/popup/popup.js` 尾批补建词典块上，三处重复劳动：
  1. `appendNextDeferredGlossaryBlock` / `layoutMasonry` 用 `visibility` 预藏新卡片。它是继承属性，显示时整张卡片全部后代重算一遍样式。
  2. `layoutMasonry` 先读容器宽再写布局：新内容先按 CSS grid 完整算一遍，切成绝对定位后全部重来；尾批卡片也没有列宽，先按内容自适应量一遍。
  3. 词典样式作用域只有 `[data-dictionary="名"]`。浏览器的祖先快速排除只看类名 / id / 属性名、不看属性值，每本词典的规则都要在其他词典的全部节点上试配（take 约 1800 万次）。
  4. 长释义切块（BUG-3274）漏掉整类词典：只认 `div/p/ul…`，全用 `<span>` 搭结构的 MDX 词典（柯林斯、Collins）整本不切；样式里出现 `list-item`（多半只是折叠箭头 `summary`）就整本禁切。
  5. `contentvisibilityautostatechange` 会冒泡：词条里每个切段变可见，`__fushiOnLazyEntryVisibility` 都当成整个词条变可见，把整条重新摆位一遍。
- **[x] ① 已修复** — 预藏改 `clip-path`（不继承）；先写最终布局与列宽再读，首词条首帧就进 masonry，列数按词条最终词典本数算；每本词典的容器与样式前缀带专属类名（`:where()`，特异度不变）。切块认 `<span>`；`list-item` 只在 `<ol>` 内、不自成列表的段禁切（Chrome 实测只有这种会改变编号）；空闲预热把嵌套段一次放开。可见性事件只认发给自己的（`ev.target`）。制卡导出走 `constructDictCss` 自带前缀，不受影响。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_render_tail_batching_test.js` ⑨⑩，`popup_lookup_perf_bug3274_test.js` 4b' / 4b'' 与第 2 节冒泡用例，`popup_custom_css_diff_test.js`、`popup_dict_masonry_guard_test.dart`。
- **实测**（Chrome，2 列、全部展开，旧 → 新，全部补完 / 单次最长卡住）：
  - 字体首次加载：take（38 块）2252 → 366 ms / 631 → 53 ms；取る（105 块）1562 → 1025 / 297 → 185；neko 644 → 529 / 208 → 159。
  - 同页再查：take 1656 → 646 / 491 → 67；取る 854 → 655 / 139 → 58；neko 226 → 139 / 无长任务。
  - 默认设置（折叠、1 列）：take 559 → 436，取る 650 → 574。
  - take 补完后的空闲预热：总 CPU 5.9 → 4.8 s。
  - Mac 真 WKWebView（不切块，只含 1–3）：take 约 1020 → 405 ms。
- **等价性**：Chrome 逐元素计算样式与几何零差异；预热结束后 take 11 张、取る 32 张大卡逐像素比对，仅取る 1 张差 1 个抗锯齿像素。WKWebView 上旧版个别卡片高度残留 2～3 px，新版与强制重建渲染后的结果一致。
