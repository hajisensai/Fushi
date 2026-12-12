## BUG-5994 · 小说连续滚动取消桌面原生复制选区

- **报告**：2026-12-09，Windows 小说横排阅读：从上往下拖选文字后，滚动鼠标滚轮，已有复制选区全部消失，无法接着扩选。
- **真实性**：✅ 真 bug。`fushi/assets/reader_engine/mode_continuous.js:122` 在内容轴位移后调用 `_clearSelectionOnViewportChange()`，进入 `selection.js:4346` 的查词高亮清理；其共用的 `clearSelection()` 无条件 `removeAllRanges()`，连独立的浏览器原生复制选区一起删除。真实 Chromium 中旧代码把滚动前的 160 字符选区清成空串。
- **[x] ① 已修复** — 本 PR 将滚动清理与完整清理的原生选区策略分开：滚动仍撤掉查词状态、CSS 高亮 / wrapper、手柄并通知宿主，但保留原生 anchor/focus；显式翻页、VN 换屏、新查词和关闭仍默认完整清理。活动手柄 / 长按拖选保护不变。
- **[x] ② 已加自动化测试** — `test/js/reader_native_selection_scroll.test.mjs` 执行完整生产引擎与真实 DOM Range，覆盖横 / 竖排、正 / 反向、查词状态共存、连续多次滚动和扩选；修改前 8/8 因选区清空失败，修改后 8/8 通过。更新 `reader_selection_viewport_behavior_test.js` 的滚动期原生选区预期，275 场景通过；手柄命中测试及 24 个 mutation 通过；引擎装配 / 桥接 / 三模式与新增回归共 52 测试通过。
- **真实输入证据**：`tool/reader_pitch_headless/native_selection_scroll_probe.mjs` 在 Windows Edge Chromium 加载完整生产引擎，用真实鼠标拖选、按住滚轮滚动、继续拖选、Ctrl+C 复制事件和松开后的滚动。无查词高亮、实际 CSS Highlight、实际 DOM wrapper 三种场景均保留原 160 字符并扩选到 284 字符；查词高亮 / wrapper 清理正常。`npm install --prefix test/js` 后，以 `CHROME_PATH` 指定 Chrome/Edge，运行该探针即可复验。复制事件被截获以避免改写系统剪贴板，此证据不代表系统剪贴板写入验证。
- **备注**：本机缺少 Flutter 3.50.0 SDK，未运行 Flutter 守卫测试或构建应用包，尚未在完整 Fushi 应用内复测；以上是 Windows Chromium 的生产阅读器引擎验证，不冒充应用端到端验收。分页 / VN 的清理路径由既有行为测试与三模式装配测试覆盖。
