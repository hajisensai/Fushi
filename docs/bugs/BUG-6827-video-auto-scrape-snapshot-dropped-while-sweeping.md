## BUG-6827 · 自动刮封面正在跑时入库的本地视频被漏掉
- **报告**：2026-12-24（盘点 BUG-6824 同类写法时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/home_video_page.dart:6076` 与 `fushi/lib/src/media/video/scraper/auto_scrape_service.dart:94` 在跑时直接返回。书库变化信号每次只来一次，漏掉的书要等下一次入库或重新打开视频页。修前行号按 bda9dbd572d。
- **[x] ① 已修复** — `sweep` 记下最新快照，经 `CoalescedAsyncRunner` 在本轮结束后补一轮；页面侧的提前返回删掉。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/scraper/auto_scrape_service_test.dart`「一轮在跑时送来的新快照由补的一轮处理，不丢」。
- **备注**：无。
