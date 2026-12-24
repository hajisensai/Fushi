## BUG-6480 · Kavita 读完一章后重读，被当成别的设备推进、弹假冲突
- **报告**：2026-12-25（复审 PR #5796 时提出）
- **真实性**：✅ 真 bug。行号按 aaa295ae8a9。本机读完推的是末页下标（总页数减 1）并记为基线，随后标已读；上游 `Kavita.Services/Reading/ReaderService.cs` 的 `MarkChaptersAsRead` 把 `PagesRead` 设成总页数。`packages/fushi_engine/lib/media/kavita/kavita_models.dart:444` 原样收下这个数，服务器与基线于是永远差一页。全程离线重读后联网打开弹假冲突是原有的；推送前校验改按页比之后（PR #5796），重读时打开的拉取超时、之后网络恢复，每次推送也被拒。
- **[x] ① 已修复** — 服务器页在协议层入口就归一成页下标：`getProgress` 必须带总页数，`KavitaProgress.fromJson` 用 `kavitaPageIndex` 换算；打开裁决、推送前校验、后台对账、清理只见得到归一后的页。作品页列表的 `pagesRead` 也走同一个换算。
- **[x] ② 已加自动化测试** — `fushi/test/media/kavita/kavita_epub_sync_test.dart` 与 `kavita_manga_sync_test.dart`「标已读后服务器进度 = 总页数」各 3 条（假服务器照上游记账）、`kavita_book_cache_test.dart`「读完后标过已读再重读」、`packages/fushi_engine/test/media/kavita/kavita_api_test.dart` 的归一断言。
- **备注**：漫画的页数取自描述符，服务器后来给这章加了页、描述符还没刷新时，超出旧页数的进度按旧末页算，刷新作品页后恢复。
