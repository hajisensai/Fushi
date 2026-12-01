## BUG-5756 · pdf-companion-lookup-no-pause
- **报告**：2026-12-02（PR #4776 复审时实现方发现，集成方拍板登记为功能缺口）
- **真实性**：✅ 真缺口。PDF 阅读器挂了有声书伴读（`fushi/lib/src/pages/implementations/reader_pdf_page.dart:175` 的 `_audiobookController`），但查词时不看「查词时暂停」开关（`ReaderFushiSource.pauseOnLookup`，`fushi/lib/src/media/sources/reader_fushi_source.dart:1718`）：小说阅读器在 `fushi/lib/src/pages/implementations/reader_fushi/lookup.part.dart:88` 按它暂停伴读、漫画阅读器经 `MangaLookupPause`（`fushi/lib/src/media/manga/reader/manga_lookup_pause.dart`）暂停朗读，PDF 页没有对应接线，`dropLookupPauseMark` 只能写成空实现（`reader_pdf_page.dart:92`）。用户在设置里开了「查词时暂停」，PDF 里查词伴读照样往下放；制卡后「关闭弹窗、不续播」在 PDF 里也就没有可撤的标记。
- **[ ] ① 未修复** — 根本方案：PDF 页查词开闭像漫画阅读器那样接一份按住（`PlaybackHoldSet` / `MangaLookupPause` 同形的持有集合，开关读 `pauseOnLookup`、恢复读「查词后恢复」），`dropLookupPauseMark` 撤这份按住；同时把 `close_popup_after_mining_test.dart` 空实现清单里的 `reader_pdf_page.dart` 去掉。
- **[ ] ② 未加自动化测试** — 计划：PDF 页 widget 测试，开「查词时暂停」后开查词伴读暂停、关栈续播；「关闭、不续播」后关栈不续播。
- **备注**：PR #4776 只把它登记为缺口，不在该 PR 内实现（功能新增，不是该 PR 的回归）。
