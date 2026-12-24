## BUG-6440 · 对账扫描把用户自己的有声书、恢复前的有声书、登记成来源的书库目录当孤儿删掉
- **报告**：2026-12-24（[#5715](https://github.com/hajisensai/Fushi/issues/5715)、[#5716](https://github.com/hajisensai/Fushi/issues/5716)、[#5717](https://github.com/hajisensai/Fushi/issues/5717)，读代码发现）
- **真实性**：✅ 真 bug，三条是同一个根因：回收器用「库里按 `fushi-root:` 文本查不到」当「没人要、可以删」。
  - 桌面老安装（flat 布局）的 documents 根就是用户的「文档」，`packages/fushi_engine/lib/foundation/managed_file_keeper.dart` 的未登记扫描把用户自己的 `Audiobooks` 里的内容全收走。
  - `packages/fushi_core/lib/src/database/stored_path_rewrite.dart` 登记来源时把受管区域里的路径改判成 `fushi-src:`，账本引用随之释放；回收前核对只认 `fushi-root:` 文本，于是删掉整批书。
  - 覆盖恢复 / 回滚只换数据库文件，替换前才入库的有声书在新库里没有登记，首轮对账就删，「撤销替换」只剩库行。
- **[x] ① 已修复** — ① 根与用户共享（`StorageRootTable.scopeOf` 非空）时只收名字能证明是 Fushi 派生的持久目录；② 登记来源不改判受管区域里的文件；③ 回收前核对再按本机位置比一遍（`fushi-src:` / `fushi-ext:`、Windows 与 macOS 的大小写），含来源根的目录一律不删；④ 替换前的库还保留着时（覆盖前快照、回滚前还原点、服务端 `pre-restore` 目录，最长 30 天），替换之前就在盘上的条目先留着。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/foundation/managed_file_keeper_test.dart`（共享根、整库替换、登记来源、权威核对四条）、`packages/fushi_core/test/restore_points_test.dart`、`fushi/test/sync/overwrite_snapshot_recovery_test.dart`、`packages/fushi_server/test/server_backup_test.dart`。
- **备注**：没有在真机上复测。
