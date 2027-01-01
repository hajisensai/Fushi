## BUG-7066 · PDF 每次重开都回到更前面的一页
- **报告**：2026-12-16（反馈 9yIjrfNBey）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/reader_pdf_page.dart` `_onViewerReady` 在 viewer 就绪后才用 200 毫秒动画翻到存着的页。这时后面各页尺寸还按首页估，动画终点按估值算死；途中真实尺寸到位、版面变长，停下来的是更靠前的一页，随后又被存成新位置，所以每次重开都再往前一点。
- **[x] ① 已修复** — 存着的页经 `calculateInitialPageNumber` 当初始页一步到位，不再有就绪后的翻页动画。版面定下来之前由 `fushi/lib/src/pdf/pdf_restore_anchor.dart` 在每次换版面时重放同一页（pdfrx 自带的按比例映射在首页比视口矮时会退一页），用户动过视口就交还默认处理。
- **[x] ② 已加自动化测试** — `fushi/test/pdf/pdf_initial_page_progressive_test.dart`。
- **备注**：假的逐步加载文档能复现：旧写法要去第 20 页却停在第 12 页。没有在真机上用原 PDF 复测。
