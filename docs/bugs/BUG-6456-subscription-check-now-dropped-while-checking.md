## BUG-6456 · 订阅检查正在跑时新建 / 手动检查的订阅被漏查
- **报告**：2026-12-24（盘点 BUG-6454 同类写法时发现）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/download/video_download_subscription_service.dart:295` 的 `checkNow()` 在跑时直接返回那一轮的 Future。那一轮可能已查完到期订阅，刚建好的订阅没查到；随后的重排又被 `hotInterval` 夹住，默认要再等 5 分钟，而 `checkNow()` 已报完成。修前行号按 bda9dbd572d。
- **[x] ① 已修复** — 检查改经 `CoalescedAsyncRunner`：在跑时的调用补一轮，返回的 Future 在补的那一轮之后才完成；`stop()` 后不再补。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_subscription_cadence_test.dart`「一轮检查收尾时新建的订阅由补的一轮检查」（修前 0 次搜索）与「stop() 之前登记的补查不再起跑」。
- **备注**：无。
