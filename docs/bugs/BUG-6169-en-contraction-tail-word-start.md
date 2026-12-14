## BUG-6169 · 点英文缩合形撇号后半截（don’t 的 t / it’s 的 s）从后半截起查
- **报告**：2026-12-15（用户：英语查词问题核实清单第 1、5 条）
- **真实性**：✅ 真 bug。词首回退刻意不跨撇号（BUG-2056：l’homme 点 homme 要从 homme 起查），于是点 `don’t` 的 `t`、
  `it’s` 的 `s`、`they’re` 的 `re`，送进引擎的是 `t …` / `s …` / `re …`，命中字母 T / S 或 re 的词条。
  根因：`fushi/assets/popup/selection.js:804`、`fushi/assets/reader_engine/selection.js:3157`（`selectionStartFor`）、
  `fushi/lib/src/lookup/latin_word_lookup.dart:41`（`latinWordRangeAt`）、`fushi/lib/src/media/video/subtitle_transcript_text.dart:812`
  （`subtitleTranscriptLookupSpan`）四处词首回退都在撇号处停下，不区分英语缩合形与法语省音。
- **[x] ① 已修复**（2b449dd0806）— 四处统一加一步：后半截是英语缩合 / 所有格的固定写法（s t d m re ve ll，大小写不敏感）、撇号两侧都是
  词内字母时，起点再退到撇号前那个词的词首（可连退：shouldn’t’ve）。法语 / 意大利语省音的后半截是实词，不在表里，行为不变。
  阅读器版跨相邻文本节点（漫画 OCR 每个字格一个节点，DON’T 点 T 从 D 起查）。Dart 两处共用 `backOverContractionTails`。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/phrase_lookup_whitespace_bridge_bug1773_test.js` 的 `runContractionSuite`（popup + 阅读器
  真执行，含漫画逐字节点与 l’homme / dell’arte 负例）、`fushi/test/lookup/latin_word_lookup_test.dart`、
  `fushi/test/media/video/subtitle_lookup_term_test.dart`。
- **备注**：引擎侧弯 / 直撇号四格（文本 × 词典写法）本来就通（BUG-2056 的撇号归一），本条只修取词起点。阅读器 / 漫画真机复测待补。
