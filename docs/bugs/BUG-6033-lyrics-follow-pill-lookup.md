## BUG-6033 · lyrics-follow-pill-lookup
- **报告**：2026-12-10（用户：有声书阅读器底栏顶上 Fushi 系统 UI 的「跟随音频」四个字不应该能查词；反馈 HQss48Y3jl）
- **真实性**：✅ 真 bug。根因 `fushi/assets/reader_engine/selection.js` 的 `isNonBodyText`（命中链 `getSelectableCharacterAtPoint` / walker 的唯一非正文判据）只排除 ruby 注释与不渲染元素；歌词模式胶囊 `<button id="ly-follow">`（`lyrics_mode_html.dart`）是注入页面文本流的 UI，文字被当正文查词。
- **[x] ① 已修复** — 注入页面的 UI 元素统一标 `data-fushi-chrome`，`isNonBodyText` 一处排除整棵子树（命中 / 选词 / 句子上下文共用）。
- **[x] ② 已加自动化测试** — `test/reader/reader_chrome_not_lookup_test.dart`（node 真执行 selection.js + 歌词 HTML 里所有 `<button>` / `<label>` 必须带属性的守卫）。
- **备注**：同类：阅读器 WebView 内 Fushi 自己的按钮 / 标签 / 浮层都走这个属性；选区手柄等原有排除不变。
