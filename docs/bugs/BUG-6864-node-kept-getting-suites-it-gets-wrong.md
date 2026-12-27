## BUG-6864 · node-kept-getting-suites-it-gets-wrong
- **报告**：2026-12-25（用户：查清 wight-win 为什么会这样，让调度器按实测把它派得合适，某台机器误报率高时自动少派，恢复后自动放回）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_policy.dart` 只知道节点有没有某个程序、能不能做某件事、整体快慢，不知道「这台机器总把哪类 suite 弄错」：近四天 wight-win 上自己起进程的 suite 红 8.65%（347 次里 30 次），其余 0.31%，别的机器都在 0.13% 以下；它起子进程中位慢 2.3 倍、个别 10～25 倍，撞上测试自带的 30 秒超时，但下一批照旧派给它。它本来就只有 1 个槽，减并发没有用
- **[x] ① 已修复** — `fushi/tool/sched/sched_node_wary.dart`：按改判账本与跑过的数量，把单个 suite 或「自己起进程的」整类从该节点挪开，到期自动放回；别处接不了或等满 20 分钟照样派去（`sched_policy.dart` `schedAvoidWary`）
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_node_wary_test.dart`（何时歇、歇多久、何时放回、没有别的节点时不避开）、`sched_daemon_test.dart`（账本到派发、另一台离线 / 占满时仍派去）、`sched_protocol_test.dart`
- **备注**：账本从 BUG-6861 上线后才开始记，之前的误报不算；要攒够 3 次、涉及 2 个提交才整类停派
