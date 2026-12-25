## BUG-6870 · codex-umask-077-modes
- **报告**：2026-12-25（用户：`fushi/test/tools/git_hooks_install_atomic_test.dart` 只在 codex 机器上红，期望可执行位 73、实际 64，别的机器全绿）
- **真实性**：✅ 真 bug。codex 的云端环境以 umask 077 启动，`tool/git_hooks/install.sh:188` 的 `chmod +x` 按 umask 只给属主。安装脚本尊重用户自己的 umask 是对的；根因是 worker 没有统一这项环境，`fushi/tool/dist_test/worker_proc.sh` 与 `tool/cloud_units/env.sh` 都没设 umask
- **[x] ① 已修复** — 两个入口都固定 `umask 022`：前者管所有 worker 上的准备、测试、分析、构建，后者管云端机器自己的 checkout
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_worker_umask_test.dart`
- **备注**：仓库里其它依赖 umask 的写法：安装钩子的另一处 `chmod +x`（同一脚本 170 行）、`tool/cloud_units/setup.sh`、`tool/bluray/platforms/build_android.sh`，都只供属主自己执行，不受影响；需要保密的 `tool/feedback_mark_released.sh` 自己在子 shell 里设 077，worker 的临时目录根显式 700
