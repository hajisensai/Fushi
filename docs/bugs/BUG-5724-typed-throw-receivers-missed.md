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
