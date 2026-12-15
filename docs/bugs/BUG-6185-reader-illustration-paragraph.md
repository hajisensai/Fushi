## BUG-6185 · 阅读器大图包装元素使段落在重新解析时断开
- **报告**：2026-12-14（[GitHub #5145](https://github.com/hajisensai/Fushi/issues/5145)）
- **真实性**：✅ 真 bug。`fushi/assets/reader_engine/core.js:1939,1960`、`part_seamless_chapters.js:353`、`mode_vn.js:2635` 给段落里的大图套 div。重新解析时浏览器在 div 前关闭 p，插图及后文脱离原段。
- **[x] ① 已修复** — 0c474dcb 四处都改用 span，保留原有居中盒的类名和 flex 布局。
- **[x] ② 已加自动化测试** — `test/js/reader_engine_modes.test.mjs` 在 paginated、continuous、vn 下分别包装位图和 SVG，再解析并核对段落数、文字和插图归属。
- **备注**：macOS Chrome 中用生产引擎和合成章节复测了三种模式。修复前均为两段，首段只有“前”，修复后均为一段，包含“前中後”和两张图。未在移动端 WebView 或原书上复测。
