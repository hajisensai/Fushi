## BUG-5649 · drift-background-isolate-unclosed-leak
- **报告**：2026-11-30（用户：架构重构 #4695 审查遗留）
- **真实性**：✅ 真问题（审查沿代码路径确认，未单独复现）。`packages/fushi_core/lib/src/database/database.dart:454` `_fushiDbIsolateMain`（F8 单次开库后取代了原 `_createBackgroundExecutor` / `createInBackground`）在开库 isolate 里用 `DriftIsolate.inCurrent(..., shutdownAfterLastDisconnect: true, killIsolateWhenDone: true)` 起常驻服务端。这个 isolate 不随起它的 isolate 退出，只在 `db.close()` 时收掉。测试或短命 isolate 里开了库不关，就会泄漏一个 drift isolate，带着 SQLite 连接和页缓存一起漏掉。#4695 的 `spawnOwnedIsolate` 管不到它：开库 isolate 由 `_openFushiDatabase` 的 `Isolate.spawn` 起、寿命交给 drift 服务端管。而且不能硬绑所有者：drift 服务端被 kill 时 SQLite 连接不会关闭；drift 2.33 在客户端 isolate 退出时也不回滚它开着的事务（`server_impl.dart:81`，`_executorBacklog` 只在 `_releaseExecutor` 里移除）。所以 kill 比泄漏更糟。
- **[ ] ① 未修复** — 方向：让 `AppDatabase` 的生命周期有唯一所有者，所有者退出时先有序 `close()`，再退出。测试侧加守卫或 tearDown 钩子：开过的库没关就判红。
- **[ ] ② 未加自动化测试** — 计划：测试 harness 在每个测试文件结束时统计存活的 drift 服务端 isolate 或打开的库数，非零判红。
- **备注**：来源是 PR #4695 审查（spawnOwnedIsolate，2026-11-30）。生产环境里库由主 isolate 持有、与进程同寿，影响主要在单进程 `dart test` 下的内存累积。
