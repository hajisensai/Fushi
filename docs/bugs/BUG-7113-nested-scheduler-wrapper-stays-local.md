## BUG-7113 · 变量里装着 heavy.dart 的测试被套两层，只能留在本机跑
- **报告**：2027-01-02（issue #6335，外部 PR #6386 审查）
- **真实性**：✅ 真 bug。`HEAVY="dart tool/heavy.dart --"; $HEAVY flutter test x` 里，hook 把 `$HEAVY` 当成 `$SUDO` 那样的前缀（`tool/claude_hooks/shell_inner.mjs` `commandsIn`），在中间又塞一层 `node heavy_exec.mjs`；`planHeavyOffload` 看到的可执行文件是 node，认不出是测试，不外派也不说原因。
- **[x] ① 已修复** — PR #6386：hook 按作用域跟踪变量，`heavy.dart` 与 `heavy_offload.dart` 统一剥层并说明留在本机的原因。之上的修复：
  - 命令没用到的变量不改变「原样命令」的判断（`expandCommandWords` 没展开任何词就返回原来的词）。否则 `X=1; cargo test` 让外部项目失去远程审核资格。
  - `.ps1` 不剥 `heavy_exec.mjs` 那层：由哪个 PowerShell 起它只有那层知道。
- **[x] ② 已加自动化测试** — `tool/claude_hooks/require_heavy_lease.test.mjs`、`fushi/test/tools/heavy_offload_test.dart`
- **备注**：变量装着整条重命令（`CMD="flutter test a"; $CMD`）或工具名（`F=flutter; $F test`）的，以前 hook 看不见，现在也进调度器，有用例。
