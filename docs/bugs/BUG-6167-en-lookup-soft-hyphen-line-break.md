## BUG-6167 · 英文查词：软连字符、行末连字符断词、空白串让整词 / 短语查不到
- **报告**：2026-12-15（用户：英语查词问题核实清单第 3 条）
- **真实性**：✅ 真 bug。LDOCE5++ + 真 en.json 的 FFI 探针（`fushidicts_lookup`，scan 32）修复前：
  `un­der­stand` -> 命中 `UN`（词中片段）；`under­stand` -> `under`；`well- known` / `well-\nknown` -> 只到 `well`。
  NBSP / 窄 NBSP 夹在短语里本来就能查到（链首 NFKC 把它们折成空格），不是问题。
  根因：
  - `native/fushidicts/fushidicts_src/text_processor/text_processor.cpp:318`（`get_english_processors`）整条预处理链没有任何处理器
    删软连字符、拼回行末连字符断词、折空白串，查表逐字落空；
  - `native/fushidicts/fushidicts_src/scan/word_scan.cpp:68` 的切点判据只看空格分词类字母，软连字符两侧被当成合法切点，
    整词查不到时退到词中片段 `un`。
- **[x] ① 已修复**（2b449dd0806）— `text_processor.cpp` 新增 `reflow_spaced_text` 处理器（只对含空格分词类字母的文本生效，纯日文 / 中文
  变体集逐字节不变）：删 U+00AD；字母 + 连字符 + 空白串 + 字母 各出「留连字符」（well-known）与「去连字符」（understand）两路
  变体；任意空白串折成一个 U+0020。`word_scan.cpp` 的 `is_word_internal` 把软连字符算词内字符。matched 仍是原文那段（含
  排版字符），高亮长度不变形。回测：LDOCE5++ 随机点击 11999 次 top1 变化 0（`randdiff.py`，base 0.376 ms / new 0.305 ms）；
  语料里 6276 个连字符复合词人为插入「- \n」后，3005 个从「只到前半截」恢复成整词，其余差异都是词典收的闭合写法
  （mind-set -> mindset、sledge-hammer -> sledgehammer），无误报。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/en_reflow_lookup_test.cpp`（真 `Lookup::lookup` + 真 en.json 的 e2e，含悬空
  连字符负例）、`text_processor_test.cpp`（变体产出 + 纯日文不动）、`word_scan_test.cpp`（软连字符不切词中片段）。
- **备注**：取词层把 EPUB 源码换行当终点的另一半见 BUG-6168。英式 / 美式拼写不做引擎层映射（规则映射误报不可控：
  four->for、prise->prize、acre->acer；主流学习词典两种拼写都收，LDOCE5++ 62 对常见拼写 124 个词 0 漏查）。
