## BUG-6152 · Windows 本机测试进程提前退出导致 32 个套件无有效结果
- **报告**：2026-12-14。#5164 旧头 37a19b5f0a 的 unit-0-of-6.log:40、156、197。local 第 9 批已完成 91 项且无断言失败，进程退出 255，缺少 done，stderr 为空。共 32 个套件没有有效结果。合并提交 ad722c118d 的目录守卫第 6 批也在完成 59 项后退出 255，batch-6.local.jsonl 末行为 testDone 而非 done，stderr 为空，调度器将 8 个套件重新排队。
- **真实性**：✅ 已核实。fushi/tool/test_flow/dist_results.dart:49–65 将这种退出归为无结论，fushi/tool/sched/sched_dist_job.dart:1395 在排除原节点后没有满足 Windows、golden、realdata 等约束的备用节点。进程退出原因待查。后续托管分片成功不能证明本地专属用例已经跑过。
- [ ] ① 保留子进程退出前后的诊断信息，查清退出原因及唯一可用节点失效后的恢复策略。
- [ ] ② 模拟本机在 done 前退出、无可替代节点的情况，验证未执行清单与最终判定，再在 Windows 复跑原套件。
