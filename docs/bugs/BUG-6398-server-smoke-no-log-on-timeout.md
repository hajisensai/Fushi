## BUG-6398 · server-smoke-no-log-on-timeout
- **报告**：2026-12-23（性能专项过程中发现，不是用户报告）
- **真实性**：✅ 读代码确认。`.github/workflows/build-multiplatform.yml:1008` 与 `.github/workflows/release-server.yml:582` 起服务端后最多等 30 秒；端口一直没起来时，下一句取 status 的 `curl` 直接以非零退出，没有打印 `serve.log`，看不出进程是崩了还是卡住。
- **[x] ① 已修复** — 根因是诊断写在各个检查的失败分支里：`set -e` 下 `x="$(curl …)"` 一失败步骤就结束，没写分支的语句都会跳过日志。两个 Linux 冒烟步骤改为 `source .github/scripts/server_smoke_status.sh`，由其中唯一的退出处理在退出码非零时输出 PID、存活状态、进程退出码和 `serve.log`，再以原退出码结束；请求统一走 `server_smoke_get`，都有时限；就绪前先检查子进程是否还在。
- **同类盘点**：`build-multiplatform.yml` 的 status / models / capabilities / lookup，`release-server.yml` Linux 的 status / models / subscriptions（其中两个 jq 判据原先也不输出日志），以及 `release-server.yml` Windows 冒烟（状态、模型请求抛错和 ASR 判据原先不输出日志，改为在 `catch` 一处输出 `serve.log` / `serve.err` 后重新抛出）。全仓起服务端的 CI 步骤只有这三处。
- **[x] ② 已加自动化测试** — `.github/scripts/server_smoke_status_test.sh` 用真实子进程走与 CI 步骤相同的调用，覆盖正常、等待超时、启动早退、status / models 请求失败、处理请求时崩溃、判据不满足和日志为空，核对退出码不变、日志恰好输出一次、进程被清理。`multiplatform_pr_gating_guard_test.dart` 调用它，并从全部 CI YAML 枚举起服务端的步骤，没接上共用处理、直接用 `curl` 或请求没有时限都会红。`toolchain_pins_guard_test.dart` 核对打包旧标签时从工作流固定提交补齐缺失的脚本。
- **备注**：PR 5502 的 linux-server 红过一次，正因为没有日志而没能定案；同一提交在 Windows 上起了 13 次都在 3 秒内。
