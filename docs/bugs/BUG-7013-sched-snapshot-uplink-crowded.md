## BUG-7013 · 十几台云机同时等同一条上行，代码谁也传不完
- **报告**：2026-12-31（用户：「真正卡的是往云机传代码」）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_cloud_box.dart` `publishSnapshot`：每台机器各推各的，不排队；会话作业的仓库里只有它自己那份快照，`_snapshotBase` 找不到共同基底，193 MB 整份重传；同一份快照发给第二台机器也重传。主人那台机器的日志里推送失败数以百计，约 14 台同时在推，都是对端超时。推不出去还算成那台机器的错。
- **[x] ① 已修复** — `CloudUplink` 一次发一份；`_lentBase` 先取基底的目录，只传变了的文件；`_commitOf` 同一份内容第二次只推引用；没推出去归 `link`，不怪机器也不怪测试。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`「刚取来的仓库里没有基底…」「一次只发一份…」；`fushi/test/tools/sched_daemon_test.dart`「a snapshot that does not get out counts against no node and no suite…」
- **备注**：没有在主人那台机器的真实上行上测过。
