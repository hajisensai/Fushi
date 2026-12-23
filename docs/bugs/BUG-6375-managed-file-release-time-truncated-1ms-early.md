## BUG-6375 · managed-file-release-time-truncated-1ms-early
- **报告**：2026-12-23（集成会话：受管文件回收测试偶发把刚删的文件判成「释放后又写过」，现在只在测试里等库的钟走到）
- **真实性**：✅ 真 bug。`packages/fushi_core/lib/src/database/migrations/v183/managed_file_triggers.dart` 的释放触发器写 `state_since = CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)`。不是 SQLite 的钟慢：儒略日是浮点天数，乘回毫秒后常差一点点不到整数，`CAST` 向零截断就少 1 ms——对 2 万个随机毫秒值实算，50.2% 少 1、其余相等，从不多。回收器 `packages/fushi_engine/lib/foundation/managed_file_keeper.dart` `_reclaimOneLocked` 用「文件 mtime > `state_since`」判断释放后又被写过，于是文件写完不到 1 ms 内就释放引用的，先后会颠倒。
- **后果**：只往保守一侧错，不会误删。命中时账本行被 `abandonSuperseded` 丢掉、文件留在盘上：图片区域与有声书区域过了 `orphanMinAge` 由对账扫描收回（晚收）；书的解压目录归「孤儿书找回」，用户可能看到一本刚删 / 刚导入失败的书被提议找回；其余区域没有扫描，文件一直留着占空间。要在同一毫秒内「写完文件 → 释放引用」才会命中：主要是导入最后一步失败后立刻补偿删行，或写完即删的批量清理，人手操作基本碰不到。
- **[ ] ① 未修复** — 根因修法：触发器改用不经浮点的毫秒（SQLite 3.42+ 的 `CAST(unixepoch('subsec') * 1000 AS INTEGER)` 同样要先取整，或 `ROUND(...)` 后再转；先核对各端随包 SQLite 的版本），升一级 schema 调 `recreateManagedFileTriggers` 重建触发器。`v183/i1_audiobook_identity_sql.dart` 的 `_nowMsSql` 是同一写法（只写创建时刻，早 1 ms 无后果），一并换成同一个表达式。
- **[ ] ② 未加自动化测试** — `packages/fushi_engine/test/foundation/managed_file_keeper_test.dart` 的 `write` 目前靠等库的钟走到文件 mtime 避开；修好后去掉那段等待，它本身就是回归测试。
- **备注**：只登记，未改（要升 schema）。
