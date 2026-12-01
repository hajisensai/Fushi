## BUG-5726 · 两个进程同时升级到 v183 时，升级前快照的暂存件被互相删除 / 改名，出现未分类失败或残缺快照
- **报告**：2026-12-01（第 3 批 PT 复审发现，PT 并发升级用例改走生产口径后复现）
- **真实性**：✅ 真 bug（P0 代码，尚未合入 integration/batch3）。
  - 根因 `packages/fushi_core/lib/src/database/migrations/v183/runner.dart` 的 `_snapshotBeforeV183`（arch/b3-p0-schema 的 17e2bc50a5，约 171-188 行）：先判快照是否存在 → `if (staging.existsSync()) staging.deleteSync()` → `VACUUM INTO` 同一个共享暂存名 `fushi.db.pre-v183.tmp` → 改名。这一步在任何 SQL 写锁之外执行，没有进程间互斥。
  - 主进程与 `:popup` 同时升级时：Windows 上后到的一方删不掉对方正在写的暂存件（SQLite 打开文件不带 FILE_SHARE_DELETE），抛未分类的 `PathAccessException`（errno 32），违反设计 §7.4「不出现未分类失败」；POSIX 上后到的一方会 unlink 对方的暂存件，先完成的一方随后可能把对方还没写完的文件改名成快照，「快照已存在就不重做」会把这份残缺快照当成 182 形态的唯一可信副本永久保留，违反 §2.4。
  - 复现：`packages/fushi_core/test/migration_v183/concurrent_upgrade_test.dart`（arch/b3-pt-p0-align，`DatabaseHostContext.forTests(snapshotBeforeV183: true)`）第 0 轮即红：`error DriftRemoteException: PathAccessException: Cannot delete file, path = '…\round_0\fushi.db.pre-v183.tmp' (OS Error: 另一个程序正在使用此文件，进程无法访问。, errno = 32)`；本机 Windows 与 self-linux 复跑都红（dist_test「red on both: real red」）。
- **[ ] ① 未修复** — 根本方案（交 P0 流）：快照纳入进程间互斥——先拿 SQLite 写锁（`BEGIN IMMEDIATE` / 账本行认领）再做快照，拿不到锁的一方按 `V183UpgradeBusyException` 类型化失败；或每进程唯一暂存名 + 「目标不存在才改名」的原子改名（输了的一方删自己的暂存件），不再先删一个共享暂存件再写。
- **[x] ② 已加自动化测试** — `concurrent_upgrade_test.dart` 走生产口径（升级前快照开启），断言两方要么成功要么类型化失败、快照是完整的 182 形态库（能打开、`user_version = 182`、`integrity_check = ok`、整库导出与 v182 fixture 逐字节相同）且不留暂存件，连跑 5 轮。
- **备注**：第 3 批 PT 流（arch/b3-pt-fixtures）2026-12-01 登记；P0 修好前该用例在 align 分支上是红的（真红，不加 skip）。
