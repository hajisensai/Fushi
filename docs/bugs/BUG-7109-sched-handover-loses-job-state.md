## BUG-7109 · 换代移交只交回剩余单元：排队算进运行时限，不能再去的机器丢了，旧客户端会整份重跑
- **报告**：2027-01-02（审查外部 PR #6400 时发现；原问题是 issue #6341：换代时旧调度器独自跑完剩下的批次）
- **真实性**：✅ 真 bug（在 #6400 的实现里，未发布）。根因是作业换代时要带走的状态没有一处说得全，客户端靠看事件自己拼：
  - `fushi/tool/sched/sched_protocol.dart` `kSchedPartialHandOver = 123`：123 已由别的改动发布，那一代的客户端收到 `failed(retiring)` 会把整份作业重跑。
  - `fushi/tool/sched/sched_entry.dart` `_HandoverJobHandle._elapsed`、`fushi/tool/sched/sched_session_queue.dart` `passed`：时限从提交算起，而调度器从第一批开跑才算（`sched_daemon.dart` `_start`），排队久的作业一移交就被判超时。
  - `sched_entry.dart` `_drainQueuedMore`：只留单元，丢了 `more(avoid:)`；`submit` 也没有这个字段，重试可能回到刚失败的机器。调度器自己得出的「不再去」同样丢。
  - 同一处还有两个没被审查指出的：`cancel()` 直接断开事件流，本机在跑的批次收不到停止、名额不归还；事件在中间缓存，见 BUG-7110。
- **[x] ① 已修复** — 换代时由退休的调度器一次说全：`failed` 带 `left`（还没结果的单元）、`seq`（收到了第几个 `more`）、`soFar`（首批开跑时刻、每个单元不能去的机器和原因）；客户端用唯一的 `schedHandedOn` 合上还没送到的 `more`，原样写进下一次 `submit`；新调度器据此接着算时限、避开机器。本机入口与会话队列共用它，不再各自看事件推算。门槛改成 `kSchedSinceThis`。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_handover_test.dart`（时限、移交瞬间的重试、连续两代、取消）、`sched_daemon_test.dart`（远端批次失败后移交、健康记录不误记）、`sched_session_queue_test.dart`、`sched_protocol_test.dart`。
- **备注**：还没开跑的作业也改成在原句柄里接着走，不再把作业体重新跑一遍。代数不在分支上写。
