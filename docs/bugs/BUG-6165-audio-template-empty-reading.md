## BUG-6165 · 音频源模板空读音拼成空串（与 Yomitan 不一致）
- **报告**：2026-12-15（委托核实英语查词发音时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/utils/misc/word_audio_resolver.dart` 的 `WordAudioResolver.expandTemplate`（约 569 行）把 `{reading}` 原样代成读音，读音为空就是空串。Yomitan 导入词典时把空读音补成词头（`dictionary-importer.js`：`reading = reading.length > 0 ? reading : expression`），Yomitan 兼容音频源从来收不到空读音；本仓引擎保留空读音（MDX / StarDict / DSL、英语等无读音词典、日语只写假名的词条）。查词弹窗的 `wordAudioRequestOf` 已补 `reading || expression`，但制卡（`LocalAudioEnhancement` 取卡片字段）、复习补音频等路径直接带空读音进模板：`…/{reading}.mp3` 拼成 `…/.mp3`，`?kana={reading}` 一类按读音查的源一律落空。IPA 读音（`/ˈrʌn/`）经 `Uri.encodeComponent` 整体编码，URL 本身不坏。
- **[x] ① 已修复** — `expandTemplate` 里读音为空时 `{reading}` 代词头（与 Yomitan 同一语义）。PR `pr/en-lookup-audio`。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/word_audio_resolver_test.dart` 的「expandTemplate（英语词典：空读音 / IPA 读音 / 短语）」组。
- **备注**：本地音频库查询（`LocalAudioDb._queryMetas`）不经模板，空读音时本就只按词形查，未改。
