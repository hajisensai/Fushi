## BUG-6431 · 翻阅页「正在建立索引」列出几十本词典名、占满屏幕且永远不结束
- **报告**：2026-12-23（用户：「这个太占空间了，而且好像要很久」「问题是也不应该要列在那，不然占位置」）
- **真实性**：✅ 真 bug。原生 `headword_browser.cpp` 的 `state()` 对「没有 `headwords.index`」一律回 `Building`，而 Yomitan 类词典根本不支持建这份索引（`headword_index.cpp` 的 `build` 会直接跳过），于是永远停在「正在建立」；`dict_browse_widgets.dart` 的提示又把这些词典逐本列名。
- **[x] ① 已修复** — `headword_index::supports` 成为「这本能不能建」的唯一判据，`build` 与 `state` 共用；不支持的回 `Unsupported`。提示只剩一行小字，不列词典名，删掉 i18n key `dict_browse_index_building_names`。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/headword_index_test.cpp`（未建索引的 Yomitan 词典 → `Unsupported`）；`fushi/test/pages/dict_browse/`。
- **备注**：
