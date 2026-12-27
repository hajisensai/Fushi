## BUG-6905 · 开发构建的崩溃被记到安装版头上
- **报告**：2026-12-25（核对应用内反馈 A6IY4r7KCF 时发现：报告写安装版 3.4.2-debug.38535 原生崩溃，转储里的程序是某个 worktree 的 Debug 构建）
- **真实性**：✅ 真 bug。没设 `FUSHI_TEST_ROOT` 的开发构建与安装版共用 `%LOCALAPPDATA%\Fushi\crashdumps\crash_summary.log`；`fushi/windows/runner/crash_dump.cpp` `AppendCrashSummary` 不写是哪份程序，`fushi/lib/src/diagnostics/previous_exit_log.dart` 谁先启动谁就把所有行认成自己的「上次崩溃」并清空文件。反过来安装版的崩溃也会被开发构建吃掉。
- **[x] ① 已修复** — 摘要行尾写 pid 与程序完整路径；启动时只认领路径与自己相同的行，别的构建的行原样留给它们自己。路径只用来比对，不进报告。没带路径的旧格式行照旧认领。
  - 同一机制的另外几份共用证据一并分开：Windows 会话标记按程序路径各一份（`session_marker_<路径哈希>.json`，旧的 `session_marker.json` 改名认领一次），「上次进程」与按 pid 查的 Windows 事件日志因此只看自己的；`session_end.log` 由 runner 改为追加并带时刻，读取端只取走自己 pid 的记录，别家的留着。
  - 设了 `FUSHI_TEST_ROOT` 环境变量时，native 把证据写在 `<测试根>\logs\native`，读取端却一直读 `%LOCALAPPDATA%`，会读走并清空安装版的证据；路径解析统一到 `diag_channels.dart` `resolveWindowsEvidencePath`，与 native 同一判据（崩溃转储页同改）。
- **[x] ② 已加自动化测试** — `fushi/test/diagnostics/previous_exit_log_test.dart`「别的构建的崩溃行不算到自己头上，留给那份构建认领」与「Windows：几份程序共用诊断目录时各认各的（BUG-6502）」组；`fushi/test/diagnostics/diag_channels_test.dart`、`fushi/test/utils/misc/crash_dump_locator_test.dart` 的测试根用例
- **备注**：未做真实崩溃的端到端复测；`crash_dump.cpp` 的改动未在 Windows 上编译 / 实机关机验证。活动面包屑（`activity_*.breadcrumb` 等）仍共用同一目录，只影响日志里的附加说明，不参与闪退判定。
