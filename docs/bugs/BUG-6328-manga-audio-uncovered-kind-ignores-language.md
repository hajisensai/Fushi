## BUG-6328 · 英文等非中日韩漫画漏念的台词被当成杂讯
- **报告**：2026-12-22（审查 PR #5460 时发现）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/tts/manga_audio/manga_audio_coverage.dart` 的 `mangaUncoveredKindOf` 只认假名 / 汉字 / 韩文是台词：拉丁字母一律归 `latin`（杂讯），西里尔 / 泰 / 阿拉伯文归 `symbols`。英文、俄文等漫画已标注页上漏掉的台词因此从不标注意、也不按页列出。同一文件还重写了一份「该念的块」筛选，没有用 `manga_audio_unscripted.dart` 的 `mangaOpenBlocks`。
- **[x] ① 已修复** — `mangaScriptCoverage` 必填 `language`（书的内容语言）：中日韩内容只认这几种文字，别的内容语言认任何文字的字母；没声明语言时看全卷哪一类字母多（`mangaSpeechIsCjk`）。内容语言用不到的文字统一归 `foreign`（取代 `latin`）。「该念的块」收成 `mangaOpenBlocksOnPage`，与「没进稿的页」共用。控制通道经 `MangaAudioVolume.coverage`、工作台经快照计算，都带上书的语言。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/tts/manga_audio/manga_audio_coverage_test.dart`「按内容语言判像不像台词」、`fushi/test/media/manga/audio/manga_audio_workbench_view_test.dart`「没进句子的台词块按内容语言认」。
- **备注**：非中日韩内容里认花了的拉丁字母（如「IIl」）分不出来，会算像台词；只影响提示，不影响生成。
