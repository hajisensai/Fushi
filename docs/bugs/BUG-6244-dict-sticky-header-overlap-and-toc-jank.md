## BUG-6244 · 词典滚动时粘顶标题栏错位遮挡正文，隐藏目录搜索与词典翻阅及后台建索引
- **报告**：2026-12-18（用户反馈截图与体验问题）
- **真实性**：✅ 真 bug
  - **滚动标题错位**：`fushi/assets/popup/popup.css:4814-4818` 对 `.glossary-section > .category-body > .glossary-group > .dict-label` 无条件设置 `position: sticky; top: var(--fushi-sticky-top, 0px)`。多列 masonry 下 `.glossary-group` 是 `position: absolute` 的 `<details>`，Chromium (WebView2) 对其内部 `<summary class="dict-label">` 的 sticky 偏移计算异常，会将页面 `scrollTop` 叠到所有展开卡片的标题栏上，向下滚动时卡片顶部留白且标题栏漂移覆盖正文。
  - **首次打开目录加载卡顿**：`fushi/assets/popup/popup.js:10974` 渲染完成后自动触发 `__fushiTocSchedule()`，遍历所有词典 DOM（调用 `getComputedStyle`、注入 `.fushi-toc-crumb`、挂全局滚动监听、绘制小地图）。
  - **词典翻阅与后台建索引开销**：`fushi/lib/src/models/dictionary_maintenance_service.dart:115` 启动维护自动调用 `_ensureHeadwordIndexes()` 给所有存量释义词典补建 `headwords.index`，且 `home_dictionary_page.dart:791` 每次查词后调用 `_refreshBrowseBridge()` 拉取翻阅桥状态与候选。
- **[x] ① 已修复** — ① `popup.css` 将 `.dict-label` 的 `position: sticky` 收敛到 `html.fushi-toc-enabled` 且非多列 masonry（`:not([data-masonry-cols])` / `[data-masonry-cols="1"]`），根除多列滚动标题错位；② 新增 `kPopupTocSearchFeatureEnabled = false` 与 JS `__fushiTocFeatureEnabled()`，隐藏目录/内容内搜索全部入口与设置项，停用自动目录构建与快捷键拦截；③ 新增 `kDictBrowseFeatureEnabled = false`，隐藏词典翻阅开关/入口/设置项，停用启动期 `_ensureHeadwordIndexes()` 与查词后 `_refreshBrowseBridge()`；同步更新浏览器扩展镜像（`generate-content-css.mjs` + `sync-mirrors.mjs`）。
- **[x] ② 已加自动化测试** — `fushi/test/dictionary/popup_toc_search_test.js`（默认关闭不扫描不响应入口）、`fushi/test/dictionary/popup_toc_search_guard_test.dart`（CSS 禁止多列 masonry 粘顶守卫）、`fushi/test/pages/dict_browse/home_dictionary_browse_mode_test.dart`（宽/窄屏隐藏翻阅 widget 测试）、`fushi/test/pages/dict_browse/dict_browse_and_toc_hidden_guard_test.dart`（开关、启动维护与设置页守卫）。
- **备注**：待后续重做词典目录性能优化、多列粘顶方案与词典翻阅后再打开对应开关。
  - 2026-12-22（qm9Vw-nIXh）：多列粘顶已接上。真 Chromium 复现确认上面的「引擎算错」不成立——`position: sticky` 按布局坐标算、不看 `transform`，而 masonry 把卡片全放在 `top:0` 再 `translate`；改用 `left` / `top` 摆位后原生粘顶在每列都对，由 `popup_multicol_sticky_chrome_test.dart` 覆盖。
