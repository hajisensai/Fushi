## BUG-7128 · slow-test-files-hold-up-batch
- **报告**：2027-01-02（用户：「看一下反馈里面的提速，一块根本性做完」；反馈 nem8amnBw_：慢测试文件拖住整批）
- **真实性**：✅ 真问题。develop 最新耗时表里 28 个文件各超过 90 秒，最长的 `reader_kavita_adopt_jump_test.dart` 442 秒；分片再多，最慢的一片也不会比它短。成因分两类：
  - **同一件事反复做**：`BundleRules._variantsOf`（`fushi/tool/test_flow/suite_assets.dart`）对每个资产把整目录的名字重新匹配一遍；`schedWaits`（`fushi/tool/sched/sched_policy.dart`）对排队的每个作业各重算一遍整轮局面，守护进程与仿真都这样调；`_JobState.pendingMs` 每次比较先后都重新求和；`AppTestSelector.select` 对每个改动把全部测试源码扫一遍；路径正则从每个字母各试一次；`op_catalog_ratchet_guard_test.dart` 几百个模式各扫一遍几千个文件；扫描面判据重复求调用图；光晕用例按 3 倍像素比铺 1200 帧。
  - **用例本来就多**：每条真开整页、真起守护进程或真跑 git，全挤在一个文件里。
- **[x] ① 已修复** — 前一类各改成只做一次；后一类按主题分份（约定见 `fushi/tool/test_flow/suite_parts.dart`），用例与断言不变。
- **[x] ② 已加自动化测试** — `test/tools/suite_parts_guard_test.dart`（漏跑的份、两份重跑、机器要求没写全、耗时表里新出现的超长文件都红）、`suite_assets_test.dart`、`sched_policy_test.dart`、`app_test_selector_test.dart`、`op_catalog_ratchet_guard_test.dart` 各加一条。
- **备注**：另修 `video_stream_interrupted_reroute_test.dart` 一条只在 Windows 上红的用例（期望值混用了两种路径分隔符）。
