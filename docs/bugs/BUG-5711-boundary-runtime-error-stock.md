## BUG-5711 · fushi_boundary_failures_are_exceptions 账本存量 457 处待逐批清零
- **报告**：2026-12-01（架构重构 prefs-core 跟进 PR #4738，BUG-5657 守卫纳入时盘出的存量）
- **真实性**：✅ 真问题（存量）。`fushi_boundary_failures_are_exceptions` 纳入时，按「从 `on Exception` 错误边界按
  调用图可达」盘出 457 处、105 个文件（账本 `packages/fushi_lints/lib/src/ledger/boundary_failures_are_exceptions.dart`）：
  下游调用 447、不可信数据强转 8、直接抛 `Error` 2。每处是边界 `try` 体里一次会以运行期 `Error` 失败、穿过边界的访问。
  存量集中在少数咽喉点（盘点时按目标计）：`AppModel.database`（`fushi/lib/src/models/app_model.dart` `_database`
  getter 没开库就抛 `StateError`）43 处、`_isCurrentRoute` 13 处、`readSrsCollection` / `requireSrsCollection` /
  `requireSrsStore` 15 处、偏好 getter（偏好核心解码处的强转）若干。
- **[ ] ① 未修复** — 逐个咽喉点定性后按根因改，不逐个调用点改：
  - 表达**编程错误**（生命周期误用、参数违约，例如没开库就取 `database`）：改成一个专门的编程错误类型，进规则的
    编程错误白名单（`packages/fushi_lints/lib/src/rules/not_loaded_throws.dart` `isRuntimeError`，按类型认，不按
    名字字面量），调用点的计数随之消失；
  - 表达**运行期状态**（库不可用、对端没回、数据不符合预期）：改抛领域 `Exception`；
  - 不可信数据：收进类型化解析层（形状不符抛 `FormatException`）。
  每降一批，账本对应的数字同步调小（门只许减不许增，analyze 会在过期额度上报 `_stale_allowance`）。
- **[ ] ② 未加自动化测试** — 规则与账本本身就是守卫（规则单测 `packages/fushi_lints/test/boundary_failures_are_exceptions_test.dart`）；
  每个咽喉点改完补「畸形输入 / 运行期状态抛 `Exception`」的单测。
- **备注**：本条是 BUG-5657 的后续清理；BUG-5657 的机制（守卫 + 只减不增的账本）已关。
