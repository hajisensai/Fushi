## BUG-6861 · gate-machine-own-red-needs-whole-rerun
- **报告**：2026-12-25（用户：某一台机器自身的问题造成的红，在别的机器上同一提交跑绿了，合并门仍判红，害得整轮重跑，当天 5 次、每次 12～60 分钟）
- **真实性**：✅ 真 bug。`fushi/tool/test_flow/local_gate_baseline.dart` `classifyTestReds`：红的 suite 在别的节点上复跑绿了，一律记 `GateRedKind.fresh`；`fushi/tool/sched/sched_dist_job.dart` `_askReruns` 只复跑一次、结果只供人看。一次绿确实不足以改判，但流程里没有「要几次、在哪台机器上绿才够」的规则，只能由人整轮重跑到绿——实际等于一次绿就放行，还白跑一轮。近三天 wight-win 跑 2532 个 suite 红 49（1.94%，其它机器 0.03%～0.12%），其中 39 个同一提交在别处是绿的
- **[x] ① 已修复** — 判定收进唯一实现 `fushi/tool/test_flow/dist_node_fault.dart` `judgeNodeRed`：同平台另一台机器上把原来红的每条测试都真跑绿，超时 2 次、其它 3 次才算该机器问题；任何一次再红、装载失败、说不清是哪条测试、没有同平台第二台都仍是真红；被替换掉的那轮、丢失 / 中途断掉 / 多余副本批次里已经失败的测试也算「再红一次」。`dist_test` 自动逐轮复跑，合并门列为 `MACHINE FAULT`、不挡，status 写明机器与文件，改判记入 `node_faults.jsonl`，反复被改判的 suite 单列
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_node_fault_test.dart`（规则、真回归、当天 5 例、账本）、`sched_dist_job_test.dart`「whose red is it」（从派发到合并门的整条路径）、`local_gate_baseline_test.dart`
- **备注**：wight-win 本身的原因与「按误报率自动少派」是第二批。规则分不出「新引入的间歇红恰好连绿 2～3 次」，这种会留在账上
