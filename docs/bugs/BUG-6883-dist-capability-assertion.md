## BUG-6883 · 测试断言中的程序名让调度器误判节点要求
- **报告**：2026-12-26（云机测试派发）
- **真实性**：✅ 真 bug。原 `fushi/tool/test_flow/dist_plan.dart:1723-1745` 把有进程调用的套件里断言期望值中的程序名当作真的启动项。`sched_cloud_test.dart:733-739` 检查模拟节点能力，却被错误要求具备 Chrome 和 Node，Linux 节点退回且零执行。
- **[x] ① 已修复** — 仅排除断言第二参数中的纯字面量及其集合。实际表达式、计算出的期望值和其他可能作为启动参数的字面量继续计入。
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_plan_test.dart` 与 `dist_host_exe_guard_test.dart` 覆盖正反例及原套件。
