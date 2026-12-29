## BUG-6880 · 条漫滚进视口的页没有文字层，识别过的气泡点不出字
- **报告**：2026-12-28（Android 真机试用）。整章识别完成、重开这一章后，屏上某些气泡点了没反应；同一个气泡在识别进行中是能查词的，页码停在同一页不动。
- **真实性**：✅ 真 bug。正文文档只让「OCR 窗口」（`mangaOcrWindowPages`：顶页前后各一跨页 + 屏上露着的页）里的页挂字符节点。滚动报告每次都带屏上的页，但 `fushi/lib/src/media/manga/reader/page/manga_reader_navigator.dart:788`（`onScroll`）只把它记进装载器，**只有顶页换了才推给文档**。顶上是一张长页、下面是短切片时，切片一张张滚进视口而顶页不变，它们就一直没有节点；识别进行中逐页结果按记下的窗口热替换，所以那时能点。
  - 同类：条漫停在最顶上缩小、或窗口变高时也会露出新页，而 `scrollY` 不变就没有 scroll 事件，页面脚本根本不报告。
- **[x] ① 已修复** — `8d876e7812`。装载器的 `noteViewportPages`（只记不推）删掉，滚动报告走 `followViewport`：屏上的页与顶页一起定窗口，窗口变了就推，没变什么都不发。页面脚本在缩放、改窗口尺寸后也报告一次视口。滚动换窗只给刚挂上的句子补朗读高亮，不再顺带把读者滚回朗读那一句。
- **[x] ② 已加自动化测试** — `fushi/test/pages/manga_fushi_page_test.dart`「条漫：滚进视口的页立刻有文字层，不等顶页换」（真页面 + 测试扮演的 WebView）；`fushi/test/media/manga/manga_webtoon_viewport_report_js_test.dart`（真 Chromium 跑整份条漫文档）。两份在旧实现上都红。
- **备注**：分页模式的窗口只看当前跨页，不受影响。
