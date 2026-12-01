## BUG-5729 · 漫画阅读器 fire-and-forget 的选章 / 换章入口漏接错误，章被移出章表时冒未处理异步错误
- **报告**：2026-12-01（BUG-5724 盘点 #4680 接收方时顺带发现）
- **真实性**：✅ 真 bug（一类）。根因 `fushi/lib/src/media/manga/reader/manga_fushi_page.dart:2185`（修之前的行号）
  `_onSourceReviewChanged` 里 `unawaited(_continueSourceReading())`，`_continueSourceReading`（:2189）直接
  `await service.selectChapter(...)`，没有错误边界。章已被源刷新移出库里的章表时
  `online_manga_library_service.dart:430` 抛 `OnlineMangaChapterNotListed`，成了未处理异步错误，用户看不到任何提示，
  后面的 `_flushPosition` 也不跑。
  同类：换章的错误边界只在 `_switchToChapter` 里面，各导航入口在调它之前的预备步骤（读相邻章 / 章状态 / 书目录、
  落已读标记、读下载判据）都在边界外，而入口几乎都是 fire-and-forget：
  `_showChapterPicker`（按钮 `unawaited`）、`_goToAdjacentChapter`（按钮 `unawaited`）、`_jumpToBookmark`
  （书签 `unawaited`）、`_reloadIfCurrentChapterArrived`（下载表监听里 `unawaited`）、`_onReachedChapterEdge`
  （翻页队列 drain，有 `unawaited` 的 drain）。
- **[x] ① 已修复** — 新增 `manga_chapter_navigation_guard.dart` 的 `guardMangaChapterNavigation`：这一类导航的唯一
  错误边界，`Exception` 记日志 + 错误提示（章不在章表 → `manga_reader_chapter_not_listed`，源不可用 → 其
  `userMessage`，其余经 `describeOnlineSourceError`），`Error` 照常上抛。上面六个入口都包在它里面（边界放在入口
  自己身上，调用方随便 fire-and-forget）；`_switchToChapter` 的 catch 改走同一个呈现
  （`reportMangaChapterNavigationFailure`，原来直接 toast `'$error'`）。`_continueSourceReading` 拆成选章、落进度
  两步各自一个边界：选章失败照样落进度。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/online_manga_library_test.dart`：真库上选一个不在章表里的章，
  fire-and-forget 经边界，不冒未处理异步错误、出现「章节已不在列表」提示；`Error` 不被吞。页面本身是 WebView，
  入口接线没有页面级测试。
