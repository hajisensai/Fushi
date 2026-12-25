## BUG-6502 · 开发构建的崩溃被记到安装版头上
- **报告**：2026-12-25（核对应用内反馈 A6IY4r7KCF 时发现：报告写安装版 3.4.2-debug.38535 原生崩溃，转储里的程序是某个 worktree 的 Debug 构建）
- **真实性**：✅ 真 bug。没设 `FUSHI_TEST_ROOT` 的开发构建与安装版共用 `%LOCALAPPDATA%\Fushi\crashdumps\crash_summary.log`；`fushi/windows/runner/crash_dump.cpp` `AppendCrashSummary` 不写是哪份程序，`fushi/lib/src/diagnostics/previous_exit_log.dart` 谁先启动谁就把所有行认成自己的「上次崩溃」并清空文件。反过来安装版的崩溃也会被开发构建吃掉。
- **[x] ① 已修复** — 摘要行尾写 pid 与程序完整路径；启动时只认领路径与自己相同的行，别的构建的行原样留给它们自己。路径只用来比对，不进报告。没带路径的旧格式行照旧认领。
- **[x] ② 已加自动化测试** — `fushi/test/diagnostics/previous_exit_log_test.dart`「别的构建的崩溃行不算到自己头上，留给那份构建认领」
- **备注**：未做真实崩溃的端到端复测。
