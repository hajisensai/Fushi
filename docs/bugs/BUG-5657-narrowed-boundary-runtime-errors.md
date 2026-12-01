## BUG-5657 · 收窄成 on Exception 的错误边界下游仍有以 Error 抛出的运行期失败
- **报告**：2026-12-01（架构重构 prefs-core 第 9 轮自查，PR #4680）
- **真实性**：✅ 真问题（一类）。第 9 轮把约 220 处「装载前读偏好会被吞成默认值」的 catch-all 错误边界收窄成 `on Exception`
  （编程错误 `Error` 不再被吞）。收窄后，边界下游**以 `Error`（`StateError` / `ArgumentError` 等）抛出的运行期失败**
  （网络 / 文件 / 源数据不符合预期这类，本该被边界收住、给用户错误态的）会穿过边界变成未处理异常。
  直接下游（深度 1）已逐个盘点并改抛 `Exception` 子类型：
  `fushi/lib/src/pages/implementations/srs/srs_field_editors.dart`（`SrsUnavailableException`）、
  `fushi/lib/src/media/manga/download/manga_download_service.dart`（`MangaDownloadPreconditionFailed`）、
  `fushi/lib/src/media/manga/library/online_manga_library_service.dart`（`OnlineMangaChapterNotListed`）、
  `fushi/lib/src/media/discovery/sources/core_audio_discovery_source.dart`（`CoreAudioVolumeUnavailable`）、
  `packages/fushi_core/lib/src/database/database_srs.part.dart`（`ProfileNotFoundException`）、
  `fushi/lib/src/sync/fushi_server_controller.dart`（`GameStreamStartException`）、
  `fushi/lib/src/media/manga/reader/manga_reader_stream_ocr.dart`（`FileSystemException`）、
  `fushi/lib/src/media/audiobook/remote/audiobookshelf_stream_service.dart`（`AudiobookshelfNoAudioTracks`）。
  更深的调用链（深度 ≥ 2、跨包）当时既没盘点、也没有守卫阻止新写出「运行期失败抛 `Error`」——由下面的守卫
  与账本补上（经闭包 / 接口运行期才连上的按静态目标派生，见规则文档「管不到的」）。
- **[x] ① 已修复（机制）** — 根本解按「显式 + 隐式」两半：
  - **守卫**：fushi_lints 规则 `fushi_boundary_failures_are_exceptions`
    （`packages/fushi_lints/lib/src/rules/boundary_failures_are_exceptions.dart`）。不变式：`on Exception` 错误边界的
    `try` 体里没有一次访问会以运行期 `Error` 失败、穿过边界。按调用图跨库派生（复用 `not_loaded_throws.dart`，新增
    失败种类 `DerivedFailure.runtime`），只在本仓库手写的库里派生：第三方 / SDK 的 `Error` 是它们的契约，**生成库**
    （`packages/fushi_lints/lib/src/generated_source.dart`：文件名合生成模式且文件头带生成标记，与门放行
    `analyzer: exclude:` 的判据是同一份）也是生成器的契约——上一轮在 dist self-linux 上被 SIGKILL 的根因就是派生
    进了 3 千万字节的 `strings.g.dart`，排除后 app 的边界文件分两批 analyze，峰值 10～13.5 GB。来源：显式 `throw`
    一个不在编程错误白名单里的 `Error`（白名单：装载状态、`*UnavailableError` 原生库加载、`UnimplementedError`、
    `AssertionError`），以及 `dynamic` / `Object` 上的 `as`、`dynamic` 上的 `!`。嵌套边界只计最内层；边界内外的
    `try` 接住了的不计。
  - **账本**（只减不增）：`packages/fushi_lints/lib/src/ledger/boundary_failures_are_exceptions.dart`，纳入时按文件
    盘出 457 处 / 105 个文件（app 与 8 个工作区包里全部含 `on Exception` 的文件逐个 analyze，再用 app 全量 analyze 与 8 个包的全量 analyze 校对：part 文件单独分析时漏报，要随所在库一起分析），逐批清零登记为
    BUG-5711。
  - **显式 Error 的直接下游**已改抛领域 `Exception`（第 9 轮 8 处，见上；PR #4738：`srs_write_relay_channel.dart`
    类型化解码、`srs_mining._requireMiner`、AnkiConnect 端点「复习不可用」）。「复习库不可用」收成引擎里的
    `SrsUnavailableException`（`packages/fushi_engine/lib/srs/srs_unavailable.dart`），AnkiConnect handler 按它认
    「库不可用」，app 与服务端两个宿主都抛它。
  - **隐式下转型**（`final String s = json['k'];`，没写 `as`）：已解析 AST 里没有节点，规则认不出，根本机制是
    `strict-casts`，单独登记为 BUG-5710。
  - **规模口径**：按「从收窄边界可达」算，起点是挂了插件的 app 与 8 个工作区包里含 `on Exception` 的文件
    （app 129 个、包 14 个；`fushi_srs` 没挂插件，不在守卫范围内）。
- **[x] ② 已加自动化测试** — 规则单测 `packages/fushi_lints/test/boundary_failures_are_exceptions_test.dart`
  （7 条：下游 Error 报在边界访问上、直接 throw / 强转 / `!`、白名单与有类型担保的强转不报、catch-all / 内外层
  try 接住不报、async 只在 await 时报且嵌套只计最内层、跨库派生本仓库包不派生第三方包、生成库不派生而冒名的
  手写 `*.g.dart` 照样派生）；账本由门（`packages/fushi_lints/tool/gate.dart`）与 analyze 的 `_stale_allowance`
  守着与现状相等；引擎单测 `packages/fushi_engine/test/srs/ankiconnect/srs_ankiconnect_handler_test.dart`
  「复习库不可用」组。
- **备注**：第 9 轮在三处初始化总出口留下了「先 `on PrefsNotLoadedError { rethrow; }`、再 catch-all」的写法，
  PR #4738 已删掉。原因是重抛的 `PrefsNotLoadedError` 没有人接（main 早已 runApp），只会停在启动画面。三条入口
  改成共用 `AppModel._recordInitFailure`（`@failureOutlet`），任何失败（含原生库加载失败、装载状态编程错误）
  都落到专屏或「初始化失败」屏。ready-check 的计数规则：交给出口的 `try` 必须是终态（返回 `void` /
  `Future<void>` 的具名函数体的最后一条语句），这样的 `try` 按调用方各计一处，出口声明本身不计；不是终态的照常
  按访问计。app_model 的账本按三个调用方登记（24 → 26）。
