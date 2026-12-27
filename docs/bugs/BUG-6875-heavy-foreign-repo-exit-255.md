## BUG-6875 · 在别的仓库目录里跑 heavy.dart 以 255 崩溃（FormatException: Missing extension byte）
- **报告**：2026-12-25（在 fushi-layout 的 worktree 里运行 `heavy.dart -- cargo --version`）
- **真实性**：✅ 真 bug。`fushi/tool/heavy.dart` `main` 把当前目录所在的任何 git 仓库都当成本仓库的 checkout，于是照 `ensureHostNativeLibs`（`fushi/tool/test_flow/host_native_libs.dart`）起 `powershell -File <那个仓库>/tool/native_libs.ps1 -Check`。文件不存在，PowerShell 用系统代码页（GBK）报错，严格的 UTF-8 解码抛异常。不是 git 报错，与仓库属主无关。
- **[x] ① 已修复** — `heavy.dart` 只把有本仓库标志文件的目录当 checkout（`heavy_guest.dart` `heavyIsOwnCheckout`），别的目录不准备本仓库的任何东西；`ensureHostNativeLibs` 在脚本不存在时直接说明，不再起解释器。解码仍是严格的。
- **[x] ② 已加自动化测试** — `fushi/test/tools/heavy_entry_test.dart`（真实客户端在外部仓库里跑）、`fushi/test/tools/heavy_guest_test.dart`。
- **备注**：同一 PR 让登记过的外部仓库自动进调度器，见 `docs/agent/heavy-lease.md`「外部仓库」。
