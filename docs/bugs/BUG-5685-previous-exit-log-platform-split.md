## BUG-5685 · previous-exit-log-platform-split
- **报告**：2026-12-01（架构审计 diag-log-copy-paste 第 ④ 项，PR #4720）
- **真实性**：✅ 真问题（结构债，不是错误行为）。`fushi/lib/src/diagnostics/previous_exit_log.dart` 约 2500 行，Android ApplicationExitInfo、Windows 崩溃摘要 / 会话结束 / 事件日志、macOS .ips、iOS MetricKit、内存探针都堆在一个文件里。
- **[ ] ① 未修复** — 根本解：按平台拆成 `ExitEvidenceSource` 实现（android / windows / mac / ios），由同一登记表驱动；通道数据（`process_exit` 通道 map、会话标记 JSON）格式一律不变。PR #4720 已把 Windows 摘要 / 会话结束文件的定位与读后清收进 `diag_channels.dart`（`resolveLocalAppDataFile` / `readAndClearTextFile`），拆分时直接复用。
- **[ ] ② 未加自动化测试** — 拆分后现有 `test/diagnostics/previous_exit_log_test.dart` 逐条保持绿即为回归闸。
- **备注**：
