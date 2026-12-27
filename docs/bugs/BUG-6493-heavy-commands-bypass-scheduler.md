## BUG-6493 · 重活要靠人记得加前缀才进调度器，原生编译全部绕过
- **报告**：2026-12-25（用户：「应该进调度器的自动进」）
- **真实性**：✅ 真 bug。「什么算重活」写了两份：`fushi/tool/test_flow/heavy_budget.dart` 的分类和 hook 自己的名单（修复前 `tool/claude_hooks/require_heavy_lease.mjs:18`），后者没有 cargo / cmake / ctest / `dart test` / 脚本；hook 见到裸命令只会拒绝、让人重敲（`:51`）；`tool/native_libs.*`、`tool/rust_test.sh`、`run_windows_itest.ps1` 等脚本自己不进调度器，手敲或被别的脚本调时一律绕过。
- **[x] ① 已修复** — 名单只在 `fushi/tool/test_flow/heavy_commands.dart`，hook 的 `heavy_commands.json` 与 `docs/agent/heavy-lease.md` 的表由 `gen_heavy_commands.dart` 生成；hook 改为就地改写（`heavy_exec.mjs`）；脚本经 `tool/heavy_enter.sh` / `.ps1` 自己进；调度器新增 `native` 类：本机立即开始、只记账，整套原生测试有空闲云端机器就去云端（`worker_native.sh`）。
- **[x] ② 已加自动化测试** — `fushi/test/tools/heavy_commands_test.dart`（没登记的脚本、登记了却没接的脚本、生成物过期都红）、`tool/claude_hooks/require_heavy_lease.test.mjs`、`fushi/test/tools/heavy_offload_test.dart`、`sched_policy_test.dart`「native work」、`dist_shim_test.dart`「worker_native.sh」。
- **备注**：
  - 开发循环里的命令不绕路：`cargo build` 不带 `--release`、带名字过滤的 `cargo test` / `tool/rust_test.sh` / `ctest -R` 照旧直接跑。
