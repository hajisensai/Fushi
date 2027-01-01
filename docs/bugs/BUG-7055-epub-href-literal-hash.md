## BUG-7055 · EPUB 里文件名带 # 或 ? 的章节、图片打不开，目录跳转落错
- **报告**：2027-01-01（开发侧复核发现，反馈 sEmWH1m_RE）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/epub/epub_book.dart` 的 `normalizeHref` 把已经解码的存储路径再按 `#` / `?` 切一次：`a%231.xhtml` 在清单里解码成 `a#1.xhtml`，登记和查找时又被切成 `a`，于是章节、图片、封面、目录全对不上，同目录下几个这样的文件还会撞成同一个键。
- **[x] ① 已修复** — 路径归一与引用拆分分开：`normalizeHref` 只归一路径；书里写的原始引用走 `splitEpubReference`（先按分隔符拆、再解码）。已落库的解码 href 无法分辨 `#` 是文件名还是锚点，改为对照章节表，取左边正好是一章的那个 `#`。
- **[x] ② 已加自动化测试** — `fushi/test/epub/epub_parser_test.dart`（带 `#` 的章节 / 图片 / 封面 / 目录整本解析）、`fushi/test/epub/epub_book_utils_test.dart`。
- **备注**：未在真机上打开真实样书复测。
