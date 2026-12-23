## BUG-6326 · 写操作有失败项，命令行仍报成功
- **报告**：2026-12-22（#5376 审查报告第 6248 条；修复思路取自 #5421）
- **真实性**：✅ 真 bug。`packages/fushi_cli/lib/src/ctl_dispatch.dart` 只认顶层 `ok == false`，而多条写路由返回了 `failed` / `errors` 却不带 `ok`（改名搬动、扩展升级、仓库刷新、补发待制卡、Anki 动作等），全部失败时退出码仍是 0。`config run` 也不看动作结果里的 `ok: false`。
- **[x] ① 已修复** — 结论统一由 `fushi/lib/src/ops/ctl_write_outcome.dart` 标出：一项都没做成带 `ok: false`；有成有败带 `partial: true`，失败明细照旧在各自字段里（部分失败的退出码后来定为 11，见 `kExitPartial`）。`config run` 把动作结果的这两个标记带到顶层。守卫要求新写的 `failed` / `undelivered` / `errors` 必须经过它。
- **[x] ② 已加自动化测试** — `fushi/test/ops/ctl_write_failure_ok_guard_test.dart`、`fushi/test/ops/ctl_settings_body_anki_test.dart`、`fushi/test/ops/ctl_video_organize_routes_test.dart`。
- **备注**：用户取消不算失败。导入、扫描等原先就在部分失败时报失败的路由没有改。AI 整理合集请求失败但前面批次已落盘时算部分失败。
