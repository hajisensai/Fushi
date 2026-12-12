## BUG-5986 · 调度器放置轮次两次读槽记录、中途被别的调度器改掉后空断言崩溃
- **报告**：2026-12-08（agent 实测：本机几个私有调度器并发跑 gate 时，`daemon.log` 出现 `placement round failed: Null check operator used on a null value`，栈顶 `SchedDaemon._nodes`；客户端随之报 `sched: scheduler error: Null check operator used on a null value; connecting again and resubmitting`。同样的行在 2026-12-08 06:18、17:08、18:35 三个不同调度器的日志里都有）
- **真实性**：✅ 真 bug。根因 `fushi/tool/sched/sched_daemon.dart:1947`（`_nodes` 组 `warm`）与 `:3736`（`statusLines`）：`if (n.remote.warmCommit(i) != null) i: n.remote.warmCommit(i)!` 读了两次。本调度器没持有该槽时，`SshSchedRemote.warmCommit`（`fushi/tool/sched/sched_remote_ssh.dart` `warmCommit`）每次都从磁盘读本机的槽记录；两次读之间，别的调度器放掉或重新 prepare 这个槽、改写了记录，第二次读到 null，`!` 抛错，整轮放置失败。
- **[x] ① 已修复** — 两处都只读一次（`if (n.remote.warmCommit(i) case final String c)`）；`SchedRemote.warmCommit` 的文档写明它可能每次读记录、一次使用只读一次。全仓 `tool/sched` 里对 `warmCommit` / `tenureOf` 的连读只有这两处。属于实现修正，不改协议和行为，所以只更新 `behaviourHash`，不升代数。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_daemon_test.dart`「a warm commit read from the machine's record is read once per use …」：假节点的 `warmCommit` 隔一次读返回一次 null（模拟别的调度器改写记录）。修复前 `statusLines()` 与每一轮放置都会抛错，修复后作业照常跑完。
- **备注**：
