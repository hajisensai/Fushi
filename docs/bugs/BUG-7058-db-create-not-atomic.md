## BUG-7058 · 首次建库半路被杀，之后再也打不开
- **报告**：2027-01-01（查 fushi_server 测试成批超时时沿代码发现，没有用户报告）
- **真实性**：✅ 真 bug。根因：`packages/fushi_core/lib/src/database/database.dart` 的 `onCreate` 不在事务里，`createAll()` 逐条自动提交，版本号在 `onCreate` 返回之后才写。半路被杀、磁盘满或某条语句出错时，文件里留下「版本 0、表和视图建了一半」的库；下次开库又走一遍 `onCreate`，表有 `IF NOT EXISTS`，生成的视图、索引、触发器没有，撞名就抛错，之后每次都一样。
- **[x] ① 已修复** — 整个建库（含版本号）放进一个事务，要么全有、要么什么都没有。
- **[x] ② 已加自动化测试** — `packages/fushi_core/test/database_create_atomic_test.dart`：让建库在表建完之后失败，断言文件里什么都没留下、版本仍是 0，去掉原因后能正常建成。
- **备注**：已经处在半建状态的库不在此列（没有用户数据，删掉重建即可）。
