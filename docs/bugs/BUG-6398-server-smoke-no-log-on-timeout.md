## BUG-6398 · server-smoke-no-log-on-timeout
- **报告**：2026-12-23（性能专项过程中发现，不是用户报告）
- **真实性**：✅ 读代码确认。`.github/workflows/build-multiplatform.yml:1008` 与 `.github/workflows/release-server.yml:582` 起服务端后最多等 30 秒；端口一直没起来时，下一句取 status 的 `curl` 直接以非零退出，没有打印 `serve.log`，看不出进程是崩了还是卡住。
- **[x] ① 已修复** — 两个 Linux 冒烟步骤共用 `.github/scripts/server_smoke_status.sh`：就绪前检查子进程，每次 HTTP 探测有时限。进程提前退出、等满 30 秒或随后取管理状态失败时，向 stderr 输出失败阶段、PID、进程存活状态及服务日志，向上返回非零。正常时 stdout 只含状态 JSON。
- **[x] ② 已加自动化测试** — `.github/scripts/server_smoke_status_test.sh` 覆盖正常、超时、状态接口失败和子进程早退四种情况，由 `multiplatform_pr_gating_guard_test.dart` 调用。路径守卫同时检查脚本变更会触发服务端验证，`toolchain_pins_guard_test.dart` 核对打包旧标签时从工作流固定提交补齐缺失的脚本。
- **备注**：PR 5502 的 linux-server 红过一次，正因为没有日志而没能定案；同一提交在 Windows 上起了 13 次都在 3 秒内。
