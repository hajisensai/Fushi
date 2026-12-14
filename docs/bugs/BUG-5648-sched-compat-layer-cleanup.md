## BUG-5648 · 调度器过渡兼容层（旧 heavy.dart 文件锁）待清理
- **报告**：2026-11-30（集成会话审查 #4694 时要求登记的临时兼容层，不是行为 bug）
- **真实性**：✅ 临时兼容层（仓库规则：临时兼容层须写明影响范围与清理条件并登记）。位置：`fushi/tool/sched/sched_daemon.dart` 文件头 TRANSITION LAYER、`_takeLocalSlot`（slot-N.lock / slot-N.json）、`_readForeign` 的 slot 文件分支、`SchedDaemon(compat:)`。
  - 影响范围：只有本机准入。没 rebase 的 worktree 里旧 `heavy.dart` 靠 `slot-N.lock` 文件锁准入，守护进程为每个本机授权占同名 slot 文件、并把旧工具占着的 slot 文件记为 foreign，两边不超订。
  - 调度器自身正确性不依赖它：授权发出到客户端加锁之间的空窗由守护进程的 `grant-<标记>.alive` 锁覆盖（代数 10，`sched_daemon_test.dart`「a grant not taken yet counts while its issuer is alive」），删掉这层不会重复授予。
- **[ ] ① 未修复** — 清理条件（两条都满足才删）：
  1. `git worktree list` 里每个 worktree 的 `fushi/tool/sched/sched_protocol.dart` 里 `kSchedGeneration` ≥ 10（只看有没有 `sched_daemon.dart` 不够：代数 9 也有它，而代数 9 的守护进程不认 `.alive`，退休中时会删掉代数 10+ 发出、还没被领取的 grant）；
  2. 最近 7 天没有旧工具占过 slot 文件：`<状态目录>/sched-transition.jsonl`（Windows `%LOCALAPPDATA%/fushi-heavy/sched-transition.jsonl`）里没有 `at` 晚于 7 天前的行（代数 32 起，任何守护进程——共用或私有——每见到一个标签不以 `sched: ` 开头的 slot 文件持有者就记一行，带 `slot` / `pid` / `label` / `cwd`，同一持有者只记一次；文件不存在 = 代数 32 上线以来一次都没有）。查法（Git Bash）：`tail -1 "$LOCALAPPDATA/fushi-heavy/sched-transition.jsonl"`。原先查 `daemon.log` 的 `foreign slot holders:` 行，但 daemon.log 过 `kSchedLogMaxBytes` 就砍掉旧的一半，本机实测只留约 2.5 天，7 天的条件根本查不了，所以改成专用日志。

  删除内容：`_takeLocalSlot` 的文件锁、`_readForeign` 的 slot 文件分支、`compat` 选项与 `docs/agent/heavy-lease.md` §8。
- **[ ] ② 未加自动化测试** — 删除时同步删 `sched_daemon_test.dart` 的 transition layer 用例（其中「holds slot-N.lock for a grant; counts other holders as foreign」同时钉住 sched-transition.jsonl 只为旧工具记一次）。
- **2026-12-06 核对（拍板台 design-compute-scheduler 第三期收尾）**：条件 ① **不满足**，所以这层没删。`git worktree list` 25 个 checkout：20 个代数 31、主 checkout `D:/APP/vs_claude_code/fushi` 代数 19（≥10，不影响本条）、**4 个早于调度器（没有 `tool/sched/`，跑的是只认 slot 文件的旧 heavy.dart）**：`.claude/worktrees/adoring-gauss-d7c4c3`（`claude/fushi-subtitle-solution-624389`，最后提交 11-27）、`.claude/worktrees/fushi-architecture-redesign-0315a3`（最后提交 12-05）、`.claude/worktrees/review-feedback-a02772`（11-27）、`.claude/worktrees/sub-agent-novel-marking-467daf`（分支已合进 develop，只剩未跟踪的临时文件）。这四个要么删掉、要么合 develop，① 才成立；之后再等 sched-transition.jsonl 7 天无新行。条件 ② 以前的查法：daemon.log 现存的 2026-12-04 起约 2.5 天里没有非 `sched:` 持有者。
- **备注**：详见 `docs/agent/heavy-lease.md` §7b / §8。
