## BUG-5724 · 抛出点改成类型化异常后，靠 on StateError 接它的接收方静默漏接
- **报告**：2026-12-01（架构重构 prefs-core 合流后自查，PR #4680 的接收方盘点；与 BUG-5657 是同一次改动的两面：
  5657 管抛出方，这里管接收方）
- **真实性**：✅ 真 bug（一类）。#4680 把一批运行期状态的抛出点从 `throw StateError(…)` 改成类型化异常；
  沿调用链靠 `on StateError` 接它们的接收方从此接不到，编译、测试都不报。盘点
  `git diff 9e9e69fb62 e3c8218b23`（#4680 合并基 → 分支头）里改了抛出类型的全部 lib 抛出点后，真漏的两处（行号是修之前的）：
  - `packages/fushi_srs/lib/src/store/srs_core.dart:912` `SrsCore._h` 已关改抛 `SrsCoreClosedException.local()`
    → `packages/fushi_engine/lib/srs/srs_remote_store.dart:1288`（`_run` 的 `on StateError` → 409 failed）接不到，
    远程复习执行途中主机关库从 409 failed 变成路由兜底的 500 internal；
    → `packages/fushi_engine/lib/srs/srs_ctl_routes.dart:430`（重复笔记合并的 `on StateError` → 400）接不到，
    变 500；其余 srs 控制通道路由关库一直是 500。
  - `packages/fushi_core/lib/src/database/database_srs.part.dart:213` `profileUidOf` 缺行改抛
    `ProfileNotFoundException` → `fushi/lib/src/models/theme_notifier.dart:1810`（清背景图孤儿时 `on StateError`
    当「激活配置行不在」）接不到，换背景图整个失败。
  同类的文案匹配：`srs_ankiconnect_handler.dart:184`、`srs_browse.dart:641` 用 `e.message.contains('store is closed')`
  认关库（#4680 之前 Dart 侧已关抛 StateError，那两处其实接不到，是 #4680 碰巧把它修好了）。
  `srs_ankiconnect_handler.dart:175` 的 `on StateError` 接的是宿主 store 闭包明写的 StateError，#4680 没动，不漏。
- **[x] ① 已修复** — 接收方改接具体类型：`_run` 加 `on SrsCoreClosedException` → 409 failed；srs 控制通道路由表
  统一把 `SrsCoreClosedException` 映射成 409 conflict（`srsCtlRoutes` 包一层，不靠个别路由顺手接）；
  theme_notifier 改 `on ProfileNotFoundException`；两处文案匹配改 `on SrsCoreClosedException`。
  机制：fushi_lints 规则 `fushi_no_state_error_receiver`（按已解析类型认 `on StateError` / `is StateError`，
  只认 `dart:core` 的 `StateError` 本身），存量 31 个文件按「文件 × kind」登记在
  `packages/fushi_lints/lib/src/ledger/no_state_error_receiver.dart`，每条写明接的是谁明写的 StateError，只减不增。
  边界：插件不能跨库读被调方函数体，规则管不到「存量接收方的被调方以后改抛出类型」，那要对着账改。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/srs/srs_remote_store_test.dart`（关库 → 409 failed）、
  `packages/fushi_engine/test/srs/srs_ctl_routes_test.dart`（关库 → decks / merge 都 409 conflict）、
  `packages/fushi_engine/test/srs/srs_closed_store_receivers_test.dart`（内核报 CLOSED 是 `SrsCoreClosedException`；
  浏览页 / 兼容层注销在两种关库与「没有复习库」下静默返回）、
  `fushi/test/models/theme_page_backdrop_accent_test.dart`（配置行不在时换图照常、旧图收掉）、
  `packages/fushi_lints/test/no_state_error_receiver_test.dart`（规则）。
- **备注**：其余改了抛出类型的抛出点（`AudiobookshelfNoAudioTracks`、`CoreAudioVolumeUnavailable`、
  `MangaDownloadPreconditionFailed`、`OnlineMangaChapterNotListed`、`MangaOpenException`、OCR 的
  `FileSystemException`、`SourceScanRejectedException`、`SrsUnavailableException`、`GameStreamStartException`）
  的接收方都是 `on Exception` / `on Object` / catch-all 或 `is MangaDownloadPreconditionFailed`，不漏。
- **审查返修（PR #4757）**
  - 关库映射收成公开包装 `srsCtlMapClosedStore`（`packages/fushi_engine/lib/srs/srs_ctl_routes.dart`），在 SRS ctl
    的两个装配点各套一次：引擎的 `srsCtlRoutes` 与 app 的 `buildSrsMinedImportCtlRoutesFor`（`import-mined` 原先绕过
    了映射，关库成 500）。包装同时把副本已作废 / 不可用（`SrsStoreUnusableError`，`SrsStoreRetiredError` 是其子类）
    统一成 409。守卫 `fushi/test/ops/ctl_srs_closed_store_mapping_guard_test.dart`：`kSrsCtlRoot` 下任何一条路由没经
    包装就红。
  - 合并：`_mergeNotesCommand` 不再把内核文案转成 `StateError` 让路由层再 `contains('not found')`，而是在唯一认文案的
    地方抛类型化的 `SrsMergeRejected`（`noteMissing` / `differentNoteTypes`），路由按类型分 404 / 400；作废 / 不可用
    的副本走上面的统一 409。
  - 「没有复习库」：`SrsUnavailableException` 下沉到 `packages/fushi_engine/lib/srs/srs_unavailable.dart`（app 经
    `srs_providers.dart` 再导出），`srs_app_runtime.dart`、`server_ankiconnect.dart`、`server_srs.dart` 的
    `StateError('Fushi review is not available')` / 媒体库不在改抛它，兼容层 `close()` 按类型接。
  - 规则：Dart 3 模式（对象模式 `StateError()`、声明变量模式 `StateError e`、通配模式 `StateError _`）、类型字面量
    （`runtimeType == StateError`）、过滤类型实参（`whereType<StateError>()` 及其 tear-off）都算接收方；补了前缀导入、
    typedef 别名与各模式的逃逸形状测试。账减掉 `srs_ankiconnect_handler.dart`、`srs_ctl_routes.dart` 两行。
  - 作用域：插件挂到全部纯 Dart 包（新挂 `fushi_cli`、`fushi_compute`、`fushi_corpus`、`fushi_ffi_view`、`fushi_p2p`、
    `fushi_srs`、`fushi_torrent`、`fushi_web_core`），规则作用域同步加上；Flutter 插件包没挂（它们的 `lib/` 现在没有
    StateError 接收方，挂载要另过插件包的解析）。
  - 复审：泛型使用的类型实参（显式写出的与**推断得出的**一样算）是 `StateError` 时，按被调方声明签名分接收方 /
    生产方——对应类型形参出现在回调的参数位置（`future.onError((StateError e, st) => …)`），或不出现在任何值形参里
    （`whereType<StateError>()`、`const Filter<StateError>()`、`Filter<StateError>.new`、点简写 `.new()`、
    `extends Filter<StateError>`、扩展覆盖 `G<StateError>(x)`）才算接收方；直接作为值形参类型的
    （`Box(StateError('x'))`、`Future.value(…)`、`List.filled(1, …)`）与只在回调返回位置的（`xs.map((x) => StateError(…))`）
    是生产方，不算。变量 / 字段 / 参数 / 返回值上的**类型标注**（`Catcher<StateError> c`）不算接收方。

第四轮（合入 develop 之后）：develop 把 `CtlRoute` 的处理器收成私有、异常翻译改成路由上的
`bindFailureTranslator`。复习路由的关库映射原先靠「取出处理器、重建一条路由」包一层，合流后既编不过，
重建也会丢掉路由上声明的可用性门（制卡历史导入的 `availability: srs.moduleGate`）。改成接在唯一入口上的
异常翻译 `srsCtlClosedStoreFailure`；`CtlRoute` 的翻译由「只能接一个」改为「各层并列、按接上的顺序问、
第一个认得的为准」（宿主的存储翻译与子系统的关库翻译各接各的），装配守卫按 `translatesWith` 查。
