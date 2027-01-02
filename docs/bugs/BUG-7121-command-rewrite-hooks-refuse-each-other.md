## BUG-7121 · 改写命令的几个钩子互相拒绝，会话要把重活重发一遍
- **报告**：2027-01-02（用户转来的提速检查：「两个钩子都想改写同一条命令时会拒绝，让会话重发。这次见到 8 次，每次重读 15 万到 36 万 token」）
- **真实性**：✅ 真 bug。同一次调用的 PreToolUse 钩子并行跑，几份 `updatedInput` 只有一份生效。路径改写（`~/.claude/hooks/bash_static_path_rewriter.py`）、子代理等待（`subagent_wait_slice.mjs`）、重活（`require_heavy_lease.mjs`）是三个钩子，所以 `tool/claude_hooks/require_heavy_lease.mjs:446`（修复前）的 `anotherHookMayRewrite` 只能猜别人会不会改写，猜到就拒绝。带 `cd` 前缀、赋值前缀或长 `timeout` 的重活必然撞上。另外几个钩子是拷到 `~/.claude/hooks/` 的副本，不重装就过期。
- **[x] ① 已修复** — 三步收进 `tool/claude_hooks/command_hook.mjs` 一个进程依次跑，后一步接着前一步的结果，只给一份改写。路径改写移植为 `static_path.mjs`，并去掉原版不等价的改写（`SECONDS` / `IFS` 等 bash 自用变量、`source` / `eval` 会读到的变量、引号与 heredoc 里的字面量）。`install_heavy_hooks.mjs --install` 在同一次写入里换掉旧条目，钩子直接指向主检出。
- **[x] ② 已加自动化测试** — `tool/claude_hooks/command_hook.test.mjs`、`static_path.test.mjs`、`install_heavy_hooks.test.mjs`、`require_heavy_lease.test.mjs`。
- **备注**：每台机器要在主检出更新后跑一次 `node tool/claude_hooks/install_heavy_hooks.mjs --install` 才生效。没重装的旧设置走 `answerBesideOldHooks`，仍会拒绝一次并提示安装命令；所有机器都换完后可删。
