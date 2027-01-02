## BUG-7096 · 等待 helper 的默认时限盖过普通 test() 自己声明的超时
- **报告**：2027-01-02（审查 PR #6387 发现；PR 本身要修的是 `testWidgets` 里等待永不成立时挂满 10 分钟）
- **真实性**：✅ 真 bug（沿代码路径推出，未在满载机器上实测复现）。根因 `fushi/test/helpers/real_until.dart` 的 `untilReal` / `untilRealAsync`：默认 `timeout = kDefaultRealWaitTimeout`（30 秒）不分环境，普通 `test()` 声明了 2～3 分钟超时（`sched_cloud_worker_test`、`git_transfer_test`、`music_mpv_backend_real_test` 等）也在 30 秒被截断，把机器速度变成断言。同一类写法另有：`heavy_entry_fixture.dart` 的 `untilHolds`（10 秒）、三份 music real 测试的 `waitFor` / `pollUntil`（10～20 秒）、`packages/fushi_engine/test/tts/tts_test_helpers.dart` 的 `waitFor`（5 秒）。
- **[x] ① 已修复** — 默认时限按环境定：`testWidgets` 里 30 秒，普通 `test()` 里不设、只受用例自己的超时约束；上列各处默认预算一并去掉，改用同一个 helper（引擎包里的 `waitFor` 改用现成的 `pollUntil`）。调用点显式传的时限不动。
- **[x] ② 自动化测试** — `fushi/test/helpers/wait_helpers_test.dart`：「普通 test() 里不传 timeout 就没有自己的总时限」「testWidgets 里不传 timeout 就按默认总时限失败」。
- **备注**：总时限只在普通 `test()` 与 `tester.runAsync` 内有效；`testWidgets` 里 `runAsync` 外用 `pumpRealUntilAsync`（已写进注释）。`sched_daemon_test.dart` 的 `_until`（10 秒）没有一起改：换成公用 helper 后等待守卫会认出 43 处「等的状态与随后断言读的状态不同」，要逐处改判据或写明屏障，另行处理；种子测试的 `_pollUntil` 每处都由调用方显式写了时限，不属于默认值盖过用例超时。
