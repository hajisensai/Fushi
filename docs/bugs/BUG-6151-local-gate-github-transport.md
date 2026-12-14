## BUG-6151 · 本机门把 GitHub 连接中断判成测试失败或直接异常退出
- **报告**：2026-12-14。#5164 头 d3c4a8a2a2 上一次读取状态 TLS 超时，tests 在 10 秒内报 could not read the commit statuses。另一次 git fetch 报 TLS connect error: unexpected eof，进程退出 255，测试未启动。2026-12-14 重跑再次复现 fetch 中断。
- **真实性**：✅ 已核实。fushi/tool/local_gate.dart:875、1124 将 git fetch 非零结果抛出到 main；:2160–2169、2207–2209 将状态读取失败折成 GateVerdict.fail，经 :1444–1455 上报测试红。两条路径都没有测试断言失败的证据。
- [ ] ① 为获取提交和状态读取定义独立的基础设施失败结果，保留可续跑证据。取不到输入时严禁放行。
- [ ] ② 模拟 git fetch 中断、gh 状态读取失败及恢复，核对退出码、分项状态与 gate 不误绿。
