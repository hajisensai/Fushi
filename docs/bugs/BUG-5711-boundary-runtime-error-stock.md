## BUG-5711 · fushi_boundary_failures_are_exceptions 账本存量待逐批清零（457 → app 184 + 包 7）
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
- **进展（PR #4738 第二批，2026-12-01）**：app 存量 459 → 184 处（76 文件），包内 7 处沿用纳入时盘点（本机包 analyze 排队
  预计 50+ 分钟未跑，见 PR）。按类做了这些机制，不逐个调用点改：
  - **失败分类声明类型**：新包 `packages/fushi_failures`（零依赖、最底层，所有包都能用）承载 `InvariantError` /
    `ContractError` / `NativeLibraryUnavailableError`，守卫按声明库 + 类名认编程错误；`StateError` / `ArgumentError`
    不进白名单。
  - **偏好类型化读取**：`PrefStore.getPref` 返回 `Object?`，读取一律 `prefOf<T>` / `prefOrNull<T>`（`PrefCodec.typed`：
    类型不符落默认值），约 490 处 `getPref(...) as T` 改写，`AppModel._getPref` 删除。
  - **原生状态码单一映射**：fushi_compute 各域经 `throwFfcStatus`（badInput → `FormatException`、ioError →
    `FileSystemException`、cancelled → `FfcCallCancelled`、其余 → `InvariantError`）。
  - 显式抛出逐个定性（生命周期 / 参数契约 / 内核输出畸形 → 编程错误类型；文件 / 源数据 / 运行时状态 → 领域
    `Exception`），连带把「拿 `StateError` 当信号再翻译」的调用方（AACS 中继、TS 解复用、排行榜私钥）改成直接抛 /
    接领域异常。
- **剩余（按类）**：
  - SRS 内核应答（`srs_db_store.dart` `_sync2` 返回的 JSON 形状映射上的 `!` / `as`，首见证 50 处）：要给内核应答一层
    类型化解码（独立的应答类型，形状不符是内核契约破坏 → `InvariantError`），不能给 `Map` 加通用扩展——那会把外部
    JSON 的运行期失败也当编程错误。
  - 外部 JSON / 映射强转（`jsonDecode(...) as List`、`m['k'] as T` 等，分散在 sync / 阅读器设置 / TTS 选角 / 远端库缓存）：
    收进类型化解析层，形状不符抛 `FormatException`。
  - `split` 结果定位访问（`/proc/self/stat` 字段、`database.dart` 版本串、光盘路径段）：改成带校验的解析函数。
  - 还在用 `StateError` / `RangeError` 表达运行期状态的少数点（`audiobook_controller.dart` 定位越界等）与
    Galgame Hook 域的 `gal_ingame_lookup_controller.dart:1598`（改它前要先按 `docs/agent/galgame-hooking.md` 走）。
