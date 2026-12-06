## BUG-5735 · 进度仓的落地广播在调用方的外层事务提交前就发出
- **报告**：2026-12-01（BUG-5655 复审返修时自查发现，PR #4761）
- **真实性**：✅ 沿代码路径推出，未写复现测试。`packages/fushi_audio/lib/src/audiobook/reader_progress_store.dart` 的 `_commit` / `commitAll` 在**自己的** `_db.transaction` 返回后就往 `landings` 发落地；调用方若已在外层事务里（备份合并 `fushi/lib/src/sync/backup_merge_engine.dart` `_mergeMainDatabase` 的整段事务、本机作互联 host 的 `packages/fushi_engine/lib/sync/local_library_host_service/books.part.dart` `putBookProgressChecked`），drift 把内层事务做成 savepoint，内层返回时外层还没提交。外层随后回滚（合并中途失败、host 事务里后续语句抛错）时，开着的阅读器已经收到并可能跟到了一个从未落库的位置：页面显示的位置与库不一致，直到下次开书。
- **[ ] ① 未修复** — 根本方案：广播挂到「最外层事务提交成功」上，而不是进度仓自己那层。drift 没有公开的「当前是否在外层事务里 / 外层提交回调」API，需要在 `FushiDatabase`（fushi_core）上提供一个事务提交后回调的单一入口（例如在 `transaction` 包装里维护 zone 级的 after-commit 队列），进度仓经它登记广播。波及 fushi_core 的事务包装，属公共契约改动，单独做。
- **[ ] ② 未加自动化测试** — 修复时补：外层事务里 `commit` 后外层抛错回滚，断言 `landings` 没有发出。
- **备注**：只影响失败路径（外层回滚）；正常提交时广播与落库一致。
