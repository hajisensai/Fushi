## BUG-6170 · 阅读器悬浮歌词点词回落路由从被点字母起查英文词
- **报告**：2026-12-15（用户：英语查词问题核实清单第 5 条，逐入口排查时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart:1796` 在覆盖窗不可用（非 Windows、
  全局查词控制器未启动）时回落「切主窗词典 tab」，取词直调 `JapaneseLanguage.instance.wordFromIndex(text, index)`——
  日语分词器从被点字起做最长匹配，点 `understand` 的 `s` 查的是 `stand`。同一功能的覆盖窗路由
  （`floating_lyric_lookup_routing.dart`）早已走 `lookupWordAtIndex`（拉丁词回退到词首），两条路由分词漂移。
- **[x] ① 已修复**（2b449dd0806）— 回落路由改用 `lookupWordAtIndex(text, index)`，与覆盖窗同一把取词。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/floating_lyric_global_lookup_guard_test.dart`（回落段必须调 `lookupWordAtIndex`、不得直调
  日语分词器）。
- **备注**：同类的另一处是 Galgame Hook 台词浮窗点词（`gal_hook_text_overlay_controller.dart` 的 `_onLookupText`）也直调日语分词器；
  复审时一并改走 `lookupWordAtIndex`（日文台词逐字节等价，只有台词里的拉丁词——片名、英文词、罗马字——改为从词首起查），
  并由 `fushi/test/lookup/latin_word_start_single_source_guard_test.dart` 守住：`lib/` 里只有 `latin_word_lookup.dart` 可以直调
  `JapaneseLanguage.instance.wordFromIndex`。
