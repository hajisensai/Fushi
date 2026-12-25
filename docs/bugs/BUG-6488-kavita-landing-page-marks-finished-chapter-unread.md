## BUG-6488 · 联网打开 Kavita 上读完的漫画，不翻页就关，已读被清成未读
- **报告**：2026-12-25（复审 PR #5796 时提出，原有问题）
- **真实性**：✅ 真 bug。行号按 6cfa5f56823。读完的章从第 0 页看起（`fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart:745` 起选落点），`manga_kavita_sync_controller.dart` 的 `close()` 与 `MangaProgressRecorder` 的落库都把这个落点当成用户翻到的页：推上去，服务器从「读完」退回第 0 页；写进本地，下次打开又被判成「本机动过」再推一次。落点不推的规则原来只在冲突没裁决时生效。
- **[x] ① 已修复** — 落点一律不算翻页。`KavitaProgressSync` 在用户真翻过页之前忽略落点与打开时停着的页；翻走再翻回来的照常算，从落点往后翻出本章也算（只有一屏的章没有别的页可翻）。`MangaProgressRecorder` 在落点与存着的页不同时，用户离开落点前不落库，换章同样不写；用户点名打开的页照常写。
- **[x] ② 已加自动化测试** — `fushi/test/pages/manga_fushi_page_online_chapter_test.dart`「联网打开 Kavita 上读完的漫画、不翻页就关」真开两次漫画页；`fushi/test/media/manga/manga_progress_recorder_test.dart`「读完的章从头看」3 条、`fushi/test/media/kavita/kavita_progress_test.dart` 2 条、`kavita_epub_sync_test.dart`「联网打开、停在存档那一章就关书」。
- **备注**：EPUB 打开时停在存着的那一章，补报的就是它，原来在有基线时不会误推；现在走同一条规则。只有一章的 EPUB 打开后不再自动标已读。
