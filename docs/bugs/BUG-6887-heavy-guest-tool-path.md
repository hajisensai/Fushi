## BUG-6887 · 指定 Cargo 安装路径的作业仍可能改用云端工具链
- **报告**：2026-12-26（统一调度入口审查）
- **真实性**：✅ 真 bug。原 `fushi/tool/test_flow/heavy_guest.dart:330-342` 仅识别 `cargo +nightly` 一类选择工具链的参数。若使用绝对或相对路径指定 Cargo，外派后 `fushi/tool/dist_test/worker_guest.sh:135` 会使用云端默认工具。
- **[x] ① 已修复** — 在决定外派前统一识别显式工具路径，带路径的 Cargo 作业仍入队并在本机运行。
- **[x] ② 已加自动化测试** — `fushi/test/tools/heavy_guest_test.dart` 覆盖 Windows 与 POSIX 绝对路径、相对路径和不带路径的 `cargo.exe`。
