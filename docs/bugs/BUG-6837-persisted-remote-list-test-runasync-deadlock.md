## BUG-6837 · home_video_persisted_remote_list_test 等落盘时与 fake zone 互等，写盘稍慢就挂满 10 分钟
- **报告**：2026-12-25（#5811 的定向测试在 wight-mac 上超时一次）
- **真实性**：✅ 测试缺陷，产品代码没问题。
  - 现场日志（批次 `20261225-002914-wight-mac-s1-4cf28a`）：第一条用例 24.9 秒起跑，之后没有任何输出，624.9 秒报 `TimeoutException after 0:10:00`；紧接着第二条报 `Reentrant call to runAsync() denied`，说明第一条停在一个没返回的 `tester.runAsync` 里。页面已经挂上、前面的断言都没报错，只剩用例末尾的 `tester.runAsync(RemoteVideoListStore.debugFlushWrites)`（173 行）。
  - 根因：写盘由页面在 fake zone 里发起（`remote_video_list_store.dart` 的 `save`），后台 isolate 写完后的续体要靠 `pump` 冲刷；而 `runAsync` 期间没有人 pump。写盘没赶在前面 5 轮固定的 100 ms 里完成，两边就互相等死。快机器总能赶上，mac 那次没赶上。
  - 复现：把落盘目录的解析人为拖慢 2 秒，同一行稳定卡住（给它加 30 秒上限后报 `TimeoutException after 0:00:30`）。
- **[x] ① 已修复** — 等落盘改成让出真实时间与 pump 交替（`pumpRealUntil`），不再在 `runAsync` 里等 fake zone 的 Future；同文件里 5×100 ms 的定长等待一并改成等断言要读的那份状态，不加长任何超时。
- **[x] ② 已加自动化测试** — 就是 `test/pages/home_video_persisted_remote_list_test.dart` 本身；`test/build/real_async_wait_ratchet_guard_test.dart` 的存量账删掉该文件的 6 处，之后不许再写回定长等待。
- **备注**：全仓按名字查过 `tester.runAsync(…flush/drain/Writes…)`，只有这个文件的两处。
