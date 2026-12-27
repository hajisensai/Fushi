## BUG-6460 · Kavita 推送在途时关书，最后翻到的页没推上去
- **报告**：2026-12-24（盘点 BUG-6824 同类写法时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/kavita/kavita_progress_sync.dart:137` 的 `flush()` 复用在途的那次推送，那次带的是旧页；关书路径随后 `dispose()` 取消重排，最后一页（含读完标记）要等下次打开这本书才对账。修前行号按 bda9dbd572d。
- **[x] ① 已修复** — `flush()` 经 `CoalescedAsyncRunner<bool>`，在途时再推一次最新的待推页，两次都结束才返回；关书仍受原有的限时约束。
- **[x] ② 已加自动化测试** — `fushi/test/media/kavita/kavita_progress_test.dart`「上一次推送在途时关书……」（修前只推了第 3 页，没有第 9 页）。
- **备注**：无。
