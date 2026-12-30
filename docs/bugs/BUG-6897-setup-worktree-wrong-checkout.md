## BUG-6897 · setup_worktree.ps1 从别的检出启动时初始化错目录还报就绪
- **报告**：2026-12-30（合并调度器第 84 代时碰到）
- **真实性**：✅ 真 bug。`tool/setup_worktree.ps1` 用当前目录的 `git rev-parse --show-toplevel` 定位要初始化的检出，从不核对脚本自己属于哪个检出。在 A 里运行 `B/tool/setup_worktree.ps1`，初始化的是 A，照样打印「就绪」，B 里什么都没有。
- **[x] ① 已修复** — 两边都取 git 根目录比较，不一致就报错退出，并说明先 cd 到哪里。
- **[x] ② 已加自动化测试** — `fushi/test/tools/setup_worktree_wrong_checkout_windows_test.dart`（真起 PowerShell）。
- **备注**：
