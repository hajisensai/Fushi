## BUG-6886 · Windows 重活经 cmd 转发时把正则参数误当成管道
- **报告**：2026-12-26（统一调度入口审查）
- **真实性**：✅ 真 bug。原 `fushi/tool/heavy.dart:1600` 对所有 Windows 入口使用 `cmd.exe`，原 `fushi/tool/test_flow/step_processes_windows.dart:292-298` 按 C 运行时规则拼接参数。`go test -run 'Foo|Bar'` 的正则在第二次解析时变成管道。
- **[x] ① 已修复** — 外部项目按 PATH 定位工具，原生文件直接执行。批处理启动器分别处理 cmd 语法和程序参数，保留引号、百分号与空参数。
- **[x] ② 已加自动化测试** — `fushi/test/tools/heavy_command_check_test.dart` 核对路径和启动方式，`heavy_entry_test.dart` 验证 Windows 原生进程与转发 `%*` 的批处理。
