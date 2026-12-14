## BUG-5865 · db-close-yields-before-seal
- **报告**：2026-12-05（第 5 批 b3-leftovers 跑 `database_background_work_test` 时发现，非用户报告；第 3 批引入）
- **真实性**：✅ 真。`FushiDatabase.close()`（`packages/fushi_core/lib/src/database/database.dart` close）第 3 批起先 `await _rootsBinding?.cancel(...)` 再封口：哪怕绑定为 null，`await` 也让出一次，`close()` 返回前封口与「开始取消后台工作」都没发生。两条既有契约因此失效（`fushi_core/test/database_background_work_test.dart` 在 integration/batch5 尖端就是红的）：「关库时 `onCancelled` 同步触发」与「close() 一调用就封口，漏登记写手此后发的 SQL 一律被拦成取消」——让出的那一拍里漏登记的写手还能写库、后台工作晚一轮才收到取消。
- **[x] ① 已修复** — `close()` 里解绑、释放偏好缓存、封口、`quiesceBackgroundWork()` 的同步前缀（开始取消）在调用那一刻同步做完，之后才 await 解绑与 quiesce 的结果；解绑本身没有要等的收尾（返回的是已完成的 future）。
- **[x] ② 已加自动化测试** — 既有的两条用例（`onCancelled：关库时触发…`、`close() 封口：没登记的写手…`）恢复为绿即回归测试。
- **备注**：第 5 批 `arch/b5-b3-leftovers`。
