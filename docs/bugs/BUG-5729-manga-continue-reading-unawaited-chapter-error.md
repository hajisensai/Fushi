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
- **审查返修（PR #4762）**
  - 失败文案收成库层唯一一份：`fushi/lib/src/media/manga/library/online_manga_failure_text.dart` 的
    `onlineMangaFailureText`（章不在章表 / 条目不可用 / 其余归一）。阅读器导航边界、阅读器直读开章
    （`_openStreamingChapter`）、作品页开章与作品页其余失败提示都用它，作品页开章撞上章不在章表时不再落成通用文案。
  - 翻页撞章边界失败时清空翻页队列（`guardMangaChapterNavigation` 的 `onFailure: _turnQueue.clear`）：长按攒下的
    步数原先会一步一步再撞同一个失败、再弹一次错。
  - 下载表驱动的自动装载（`_reloadIfCurrentChapterArrived`）同一章同一种失败只提示一次
    （`MangaNavigationNoticeOnce`），日志每次照记。
  - 「原语离不开边界」做成 lint：`packages/fushi_lints/lib/src/rules/manga_chapter_navigation_boundary.dart`
    （`fushi_manga_chapter_navigation_boundary`，账 `lib/src/ledger/manga_chapter_navigation_boundary.dart`）。按解析出的元素认
    `OnlineMangaLibraryService.selectChapter` 与阅读器状态类的 `_openShelfChapter` / `_switchToChapter`，调用与 tear-off
    都要落在边界里（`guardMangaChapterNavigation` 实参、`...Unguarded` 成员且其引用只经边界、带接住 `Exception` 子句的
    `try`）；例外只走账本（`outside_boundary:goToChapter`，远程跳章），局限写在规则文档里。第一版文本守卫先抓到了
    两处漏网入口：伴屏点章 `_companionGoToChapter`（`unawaited`）与跳转历史跨章 `_restoreMangaJumpPoint`，都已包进
    边界；文本守卫随后删掉。
  - 自动装载的失败去重在这一章装上之后清掉（`MangaNavigationNoticeOnce.forget`），以后再失败照常提示。
  - 测试：`fushi/test/media/manga/manga_chapter_navigation_guard_test.dart`（队列清空、页面接线源码断言、
    同章同失败只提示一次、装上后重新计）；规则测试 `packages/fushi_lints/test/manga_chapter_navigation_boundary_test.dart`。
  - 复审收紧规则：原语只剩 `selectChapter`（沿覆写链）与 `_openShelfChapter`（`_switchToChapter` 自带边界，移出原语、
    账本的 `goToChapter` 条目随之删掉）；原语的值必须直接被 await / return / 作箭头体，且所在函数体是「直接交给
    guard 的闭包」「`...Unguarded` 可执行元素（任何库，含顶层函数）」或「catch 调用 `reportMangaChapterNavigationFailure`
    且不再抛的 try」之一；`...Unguarded` 的每处引用全仓都必须交给 guard；文档注释里的引用不算。作品页开章的
    `on Exception` 改走 `reportMangaChapterNavigationFailure`（`source: 'MangaSeriesPage'`）；阅读器首次打开
    `_loadOnlineBookFromShelf` 的失败呈现是整页「加载失败」态，进账本写明理由。歌词页不属于这套约定的
    `_loadLyricsPageUnguarded` 改名 `_loadLyricsPageBody`。自动装载的「装上了」判据收进 guard 的 `succeeded`
    （`mounted && !_chapterNotDownloaded`），widget 测试按「失败 → 装上 → 再失败」断言提示再出现。
  - 第四轮复审收紧「会呈现失败的 try」：只认同一函数体内、主体包住原语值的**最内层带 catch 的 try**，它要有接住
    `Exception` 的子句，且**每个** catch 子句都调 `reportMangaChapterNavigationFailure`、不 `throw` / `rethrow`（前一子句
    静默吞或再抛、内层空吞外层呈现，都报）；try 判据只认 `await`（async 函数在 try 里 `return` 的 Future 失败不进本函数
    catch），guard / `...Unguarded` 判据照旧认 return / 箭头体；`await (c ? a : b)` 两支都算直接在 await 下。作品页开章的
    `on OnlineMangaUnavailable` 子句先挂好重试态（`_challengeRetry` / `_refreshError`），再走
    `reportMangaChapterNavigationFailure('openChapter[<reason>]', source: 'MangaSeriesPage')`。规则的访问器改继承
    develop 的 `CodeVisitor`（不进文档注释）。
