## BUG-5984 · local_gate 同一 head 能并发跑两轮，互删 worktree、状态被改回 pending
- **报告**：2026-12-08（合并协调会话：已出两次事故——新一轮起来时上一轮还在收尾，收尾把新一轮的 gate worktree 删了、新一轮作废；两轮共用日志目录，GitHub 上已写好的状态被改回 pending。另：中途被停掉的一轮留下删了一半的 worktree，挡住下一轮新建，exit 70）
- **真实性**：✅ 真 bug，根因在门的运行生命周期（行号为修复前 `215acf425a`）：
  - `fushi/tool/local_gate.dart` 全程没有任何「这个 head 正在被门」的互斥，第二轮照常起跑、照常对同一 commit 发 `pending` 状态。
  - 同文件 1028 行：worktree 路径只由 sha 决定（`local-gate-<sha12>`），两轮同名；1684 行收尾按这个名字 `git worktree remove --force`，857 行建 worktree 前也按名字先删——删的可能是另一轮正在用的。
  - 同文件 1034 行：日志目录同样只按 sha，两轮共用。
  - 被 kill 的一轮不走收尾，留下注册还在、目录残缺的 worktree；857 行的 `git worktree remove --force` 对残缺目录失败，随后 `git worktree add` 因目录非空失败，exit 70。
- **[x] ① 已修复** — 分支 `fix/local-gate-baseline`（PR #5025）。`fushi/tool/test_flow/local_gate_lock.dart`：每个 head 一把 OS 排他文件锁（`<git common dir>/fushi-local-gate/locks/<sha>.lock`），持有者活着与否由 OS 锁本身判断（进程怎么死都由 OS 释放，不靠 pid、不怕 pid 复用）；第二轮在发任何状态、碰任何文件之前就被拒，退出码 75（与 0/1/64/70/77 区分），并报出持有者的 pid、启动时间、run id（读 `<sha>.json` 账本）。账本记录这一轮建的每个 worktree（建之前先记）；干净结束先删自己的 worktree 再删账本、放锁；下一轮拿到锁时若还看到账本，说明上一轮死了，按账本清掉它的 worktree（含半删的：`git worktree remove --force --force` → 删残留目录 → `git worktree prune`）。worktree 路径带 run id，收尾（放进 `finally`，setup 失败的早退也覆盖）只删账本里自己的路径，`_setUpWorktree` 不再按名字删已存在目录（已存在就报错不碰）。
- **[x] ② 已加自动化测试** — `fushi/test/tools/local_gate_lock_test.dart`：另起进程持锁时第二轮被拒并拿到持有者 pid / worktree；持有者被 kill 后下一轮接管并拿到它的账本；在真实 git 仓库里半删自己的 worktree 后清理成功、同目录可再建，旁边另一轮的 worktree 不受影响。self-mac 与本机 Windows 各跑一遍通过。
- **备注**：日志目录仍按 sha（`%TEMP%/fushi-local-gate/<sha12>`），锁保证同一 head 同时只有一轮在写它。
