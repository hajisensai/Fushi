## BUG-6972 · reclaimer-child-delete-voids-pending-dir
- **报告**：2026-12-31（排查 BUG-6970 时读代码推断，单独复现）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/foundation/managed_file_keeper.dart` 的 `_reclaimOneLocked` 用「目录修改时刻晚于释放时刻」判「释放后又被写过」并作废待删，但回收器自己删掉目录里的一项同样会刷新它。edbd2d2a502 只在一轮之内排成「先目录后文件」，下面几种先后仍会漏：目录在这一轮开始之后、或选出文件之后才释放；目录上一轮改名失败、这一轮排在文件之后重试；目录里的子目录改名成墓碑之后、删掉之前目录才释放。另外 `managed_file_ledger.dart` 的 `adoptOrphans` / `releaseUnreferenced` 先读钟再等写锁，等锁期间回收器删子项也会让修改时刻晚于释放时刻
- **[x] ① 已修复** — 落在待删目录里面的条目不单独回收（`ManagedFileLedger.insidePendingDir`，选页时与拿到写锁后各核对一次），等目录有结果再处理；删墓碑本身与收空书目录也移进写锁；交回与登记孤儿（`adoptOrphans`）的释放时刻在拿到写锁之后取，与库触发器同口径。回收器自己的动作因此一定早于罩着它的目录的释放，修改时刻更晚只可能是别人写的，「真有新内容不删」的判据不放宽
  - 「判定要删」到「拿到写锁」之间写进来的新内容早于释放时刻，回收时认不出来，所以登记前在锁里再核对一次盘面：交回时逐个文件比对（`discardIntoManagedReclaim`，只是少了东西不算变），对账扫描把判孤儿用的修改时刻带进 `adoptOrphans` 再量一次；多了或变了就不登记。`releaseUnreferenced` 与排空队列同回收器串行，时刻取在等锁之前，不开这个窗口
  - 账本与回收器的事务一律 `writeLockedTransaction`：先读后升级写锁时 SQLite 不等锁、立刻抛 `database is locked`，交回就丢了。会交回旧版本目录的五处换版写库事务（`sync_asset_package_service.dart` 四处、`tts_chapter_set.dart`）一起改。守卫 `write_lock_single_impl_guard_test.dart` 钉住这两个文件不许开延迟事务、全产品代码不许在事务中途取锁
- **[x] ② 已加自动化测试** — `managed_file_keeper_test.dart`「回收器自己动目录里的东西不让待删的目录失效」一组（用钩子排先后；含释放后真有新内容、等锁期间写进新内容都不删；文件库双连接，另一条连接持写锁时交回 / 排空 / 重建引用都等到锁）
- **备注**：库触发器记的释放时刻由儒略日换算，常早 1 毫秒；写完 1 毫秒内就删行仍会被判成写过（偏安全：不删，由对账或孤儿找回兜底）。改触发器表达式要升 schema，没动
