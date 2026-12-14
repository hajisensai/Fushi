## BUG-5828 · v183-pending-segment-gate-test-premise-gone
- **报告**：2026-12-03（第 3 批 D2-app PR #4842 合 `integration/batch3` 后跑定向测试时发现）
- **真实性**：✅ 真红（集成分支本身就红，不是合并引入的）。D3 把 `d3/backfill` 从 `PendingSegment` 换成实现后，`packages/fushi_core/lib/src/database/migrations/v183/segments.dart` 里一个 `PendingSegment` 都不剩，`pendingV183Segments()` 返回空表；`packages/fushi_core/test/migration_v183/v183_framework_test.dart:255` 的「还有 PendingSegment 时拒绝升级 182 库」用例第一行就断言 `pendingV183Segments()` 非空（「P0 时各段尚未实现」），前提消失后用例必红。门本身（`runner.dart:48` `checkV183Implemented`）还在、生产上仍然需要（以后的批次也按段登记占位），只是用例借「当前恰好有未实现段」这个时间性事实来造场景。
- **[x] ① 已修复**（第 3 批集成，合 PR #4842 后）：`DatabaseHostContext.forTests` 加 `pendingV183StepsOverride`（生产构造器恒 null），`runner.dart` `checkV183Implemented` 有覆盖就用覆盖、否则按登记表；用例自带一份未实现清单并断言 `Batch3IncompleteError.pending` 就是它。原方案：让门的判据可注入，用例不再依赖段表的当前状态。`checkV183Implemented` 改成收段表参数（缺省是 `kV183Segments`），或者 `DatabaseHostContext.forTests` 加一个 `segments` 覆盖口；用例里自己放一个 `PendingSegment` 进段表、断言抛 `Batch3IncompleteError` 并且库原样。改动在 P0 的 `runner.dart` / `database_host_context.dart`（集成负责人统一处理）。
- **[x] ② 已加自动化测试** — 就是这条用例本身，改成注入段表之后它不随段的实现进度变红。
- **备注**：同一文件里按消息字符串兜底 `Batch3IncompleteError` 的问题另见 BUG-5727。
