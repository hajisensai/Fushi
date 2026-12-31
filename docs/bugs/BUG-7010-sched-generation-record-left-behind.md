## BUG-7010 · 改了调度代码却没更新登记的代数，新检出全落进私有调度器
- **报告**：2026-12-31（用户：「云端机器为什么没自动启动，根本性修复」；#6127 合入后又发生一次）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_launch.dart` `schedScope` 只有在检出的代数和行为哈希都等于 `origin/develop` 上 `sched_generation.json` 所记的时候才用共用调度器。#6127 搬动了计入哈希的几行，没有更新登记，之后每个新检出都起自己的私有调度器。`sched_protocol_test.dart` 能抓到，但只有想到要跑它的人才会看见。
- **[x] ① 已修复** — `tool/git_hooks/sched_generation_guard.sh`：提交（含合并提交）动了 `fushi/tool` 的相关文件时，按暂存区的内容算一遍，对不上就拒绝，并给出新值和要跑的命令；不用重装钩子，约 3 秒，不排队。`fushi/tool/sched_generation.dart --write` 直接写好登记。算哈希的代码搬到 `sched_source.dart`，只有这一份。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_generation_guard_test.dart`
- **备注**：在 GitHub 上点合并不经过本地钩子；两条都改了登记的分支会在那个文件上冲突，由合并的人在本地解决时再过一遍。
