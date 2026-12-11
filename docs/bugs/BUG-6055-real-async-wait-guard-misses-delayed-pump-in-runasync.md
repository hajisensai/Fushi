## BUG-6055 · real_async_wait_ratchet_guard 漏掉 runAsync 里的 Future.delayed + tester.pump()
- **报告**：2026-12-12（post-merge 汇总，集成 PR #5136 合并后登记）
- **真实性**：✅ 真缺口（#5136 集成期间 fushi/test/media/manga/manga_series_page_download_first_test.dart「点未下载的章」按 10×50 ms 墙钟预算等开读，只在慢节点红，守卫没认出）。根因：fushi/test/helpers/real_wait_scan.dart 的 roundCappedRealWaits（:37）把 tester.runAsync 内的等待当作「已让出真实时钟」，没把「循环体 = runAsync(Future.delayed) + tester.pump()、条件按轮数封顶」识别成轮数预算的真实时钟等待。修法：扫描器认这一形状；个例修法已在分支 fix/manga-series-page-wallclock-wait（dbd989a193，改等开读 / 入队真的发生）。测试：守卫自检里补该形状的正反例。
- **[ ] ① 未修复** — 根因修法见备注
- **[ ] ② 未加自动化测试** — 见备注
- **备注**：守卫：fushi/test/build/real_async_wait_ratchet_guard_test.dart。
