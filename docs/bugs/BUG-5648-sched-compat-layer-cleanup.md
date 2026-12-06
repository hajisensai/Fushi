## BUG-5648 · 调度器过渡兼容层（旧 heavy.dart 文件锁）待清理
- **报告**：2026-11-30（集成会话审查 #4694 时要求登记的临时兼容层，不是行为 bug）
- **真实性**：✅ 临时兼容层（仓库规则：临时兼容层须写明影响范围与清理条件并登记）。位置：`fushi/tool/sched/sched_daemon.dart` 文件头 TRANSITION LAYER、`_takeLocalSlot`（slot-N.lock / slot-N.json）、`_readForeign` 的 slot 文件分支、`SchedDaemon(compat:)`。
  - 影响范围：只有本机准入。没 rebase 的 worktree 里旧 `heavy.dart` 靠 `slot-N.lock` 文件锁准入，守护进程为每个本机授权占同名 slot 文件、并把旧工具占着的 slot 文件记为 foreign，两边不超订。
  - 调度器自身正确性不依赖它：授权发出到客户端加锁之间的空窗由守护进程的 `grant-<标记>.alive` 锁覆盖（代数 10，`sched_daemon_test.dart`「a grant not taken yet counts while its issuer is alive」），删掉这层不会重复授予。
- **[ ] ① 未修复** — 清理条件（两条都满足才删）：
  1. `git worktree list` 里每个 worktree 的 `fushi/tool/sched/sched_protocol.dart` 里 `kSchedGeneration` ≥ 10（只看有没有 `sched_daemon.dart` 不够：代数 9 也有它，而代数 9 的守护进程不认 `.alive`，退休中时会删掉代数 10+ 发出、还没被领取的 grant）；
  2. 最近 7 天的 `<状态目录>/sched/daemon.log` 里 `foreign slot holders:` 行没有标签不以 `sched:` 开头的持有者：`grep -oE "slot [0-9]+ [^;]*\(pid" daemon.log | grep -v " sched: "` 为空。

  删除内容：`_takeLocalSlot` 的文件锁、`_readForeign` 的 slot 文件分支、`compat` 选项与 `docs/agent/heavy-lease.md` §8。
- **[ ] ② 未加自动化测试** — 删除时同步删 `sched_daemon_test.dart` 的 transition layer 用例。
- **备注**：详见 `docs/agent/heavy-lease.md` §7b / §8。
