## BUG-6398 · server-smoke-no-log-on-timeout
- **报告**：2026-12-23（性能专项过程中发现，不是用户报告）
- **真实性**：✅ 读代码确认。`.github/workflows/build-multiplatform.yml:1008` 与 `.github/workflows/release-server.yml:582` 起服务端后最多等 30 秒；端口一直没起来时，下一句取 status 的 `curl` 直接以非零退出，没有打印 `serve.log`，看不出进程是崩了还是卡住。
- **[ ] ① 未修复** — 方向：等待循环结束仍连不上就打印 `serve.log` 和进程是否还在，再退出；两处共用一个脚本。
- **[ ] ② 未加自动化测试** —
- **备注**：PR 5502 的 linux-server 红过一次，正因为没有日志而没能定案；同一提交在 Windows 上起了 13 次都在 3 秒内。
