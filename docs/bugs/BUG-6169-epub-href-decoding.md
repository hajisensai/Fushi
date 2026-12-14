## BUG-6169 · EPUB 书内链接和目录跳到不同锚点，错误转义可中断解析
- **报告**：2026-12-15（阅读器自查）
- **真实性**：✅ 真 bug。原 `packages/fushi_engine/lib/epub/epub_book.dart:500,534,718,1075` 把仍有转义的 Uri.fragment 直接交给阅读器，目录和图片却另行解码。原 `epub_parser.dart:1288` 对混有非 ASCII 的路径返回未解码原文，且未处理非法 UTF-8 导致的 FormatException。实测文件名“第 1章.xhtml”写成“第%201章.xhtml”后整本无可读章节。
- **[x] ① 已修复** — 9650894d 共用组件解码函数，混合文本先编码其中的非 ASCII 段，畸形转义保留原文。目录优先精确匹配已解析路径，允许文件名含字面量 %20。
- **[x] ② 已加自动化测试** — `fushi/test/epub/epub_parser_test.dart` 构造最小 EPUB 验证锚点、加号、混合文本、非法字节和含字面转义的章节。新增四例修复前均失败，修复后连同目录导航、图片、解析与内链相关测试共 115 项通过。
- **备注**：macOS Flutter 测试，不含平台 WebView 实机点击。
