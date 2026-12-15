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
  复审补齐同类：源文本条（剪贴板面板 / 应用外覆盖窗，`clipboard_lookup_text_panel.dart` 的 `sourceLookupSuffixAt`）手抄了一份词首回退、
  漏了本条规则；字位簇下标的两处（它与视频字幕）改为共用 `latinGraphemeWordStart`，不再各写回退循环。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/phrase_lookup_whitespace_bridge_bug1773_test.js` 的 `runContractionSuite`（popup + 阅读器
  真执行，含漫画逐字节点与 l’homme / dell’arte 负例）、`fushi/test/lookup/latin_word_lookup_test.dart`、
  `fushi/test/media/video/subtitle_lookup_term_test.dart`、`fushi/test/widgets/source_lookup_suffix_test.dart`；
  `fushi/test/lookup/latin_word_start_single_source_guard_test.dart` 守住「`lib/` 里不再手抄 `isLatinWordGrapheme` 回退循环」。
- **备注**：引擎侧弯 / 直撇号四格（文本 × 词典写法）本来就通（BUG-2056 的撇号归一），本条只修取词起点。
  2026-12-15 真 app 复测通过（Windows 离屏集成 runner，`fushi/integration_test/en_lookup_normalize_verify_itest.dart`，焦点驱动；
  测试词典刻意含字母词条 t / s / re / l）：paginated / continuous / vn 三模式里点 `don’t` 的 t → 扫描串 `don’t know.`、
  词头 know（en.json imperative negative 把 `don't know` 还原成 know，与 Yomitan 同序排前）+ don't；点 `it’s` 的 s → `it’s fine.`
  → it's；点 `they’re` 的 r → `they’re here.` → they're；点 `l’homme` 的 h → `homme.` → homme；均未命中 t / s / re / l。
  漫画 OCR（逐字节点，生产控制器光标脚本）点 `DON’T` 的 T → 选区从 D 起 `DON’T GO`；`L’HOMME` 点 H → `HOMME`。
  runner 退出码 0、`+1: All tests passed!`。证据：`D:\fushi-wt\verify-evidence\pr5247-en-normalize-20261215\`
  （`en-normalize.json`、`screenshots/en-lookup-<mode>-*.png`、`screenshots/observe-en-manga-ocr.png`）。
  2026-12-15 WebKit 复测通过（Mac，macOS 27.2 真 app，WKWebView，同一份 itest `-d macos`，系统语言 zh-Hans，PR 头 e63b0eba26b）：三模式点 `don’t` 的 t → `don’t know.` → know + don't；`it’s` 的 s → `it’s fine.` → it's；`they’re` 的 r → `they’re here.` → they're；`l’homme` 的 h → `homme.` → homme；均未命中 t / s / re / l。漫画 OCR 点 `DON’T` 的 T → `DON’T GO`，`L’HOMME` 点 H → `HOMME`。退出码 0、`+1: All tests passed!`。证据：`D:\fushi-wt\verify-evidence\pr5247-en-normalize-mac-20261215\`。
