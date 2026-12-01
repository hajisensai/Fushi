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
  更深的调用链（深度 ≥ 2、跨包、经闭包 / 接口运行期才连上的）还没有盘点完，也还没有守卫阻止新写出
  「运行期失败抛 `Error`」。
- **[ ] ① 未修复** — 根本解（2026-12-01 复审后按「显式 + 隐式」两半重写；原方案只管显式 `throw`，漏了最常见的一半）：
  - **隐式 Error（主体）**：不可信数据（`jsonDecode` 结果、`fromJson` 入参、MethodChannel / EventChannel 回包与
    `call.arguments`、网络 / 文件 / 互联 wire）上的 `as` 强转（`TypeError`）、`!`（`TypeError`）、下标 / `.first` /
    `.single`（`RangeError` / `StateError`）在形状不符时以 `Error` 抛出，穿过收窄后的 `on Exception` 边界。
    根本解是**类型化解析层**：所有不可信数据入口只经一层解析函数，形状不符抛 `FormatException` 或领域
    `Exception`（范式：`packages/fushi_engine/lib/srs/srs_remote_store.dart` 的 `guard`、本 PR 的
    `decodeSrsWriteRelayMessage`）；解析层之外不对解码结果做 `as` / `!` / 下标。
  - **显式 Error**：从收窄边界的 try 体可达、表达运行期状态（库不可用、对端没回、数据被并发改了）却
    `throw StateError / ArgumentError` 的地方改抛领域 `Exception`；编程错误（参数违约、生命周期误用、装载状态）
    照旧是 `Error`。
  - **守卫**：fushi_lints 新规则 `fushi_boundary_failures_are_exceptions`。不变式：`on Exception` 错误边界的 `try`
    体里没有一次访问会以运行期 `Error` 失败、穿过边界。按调用图跨库派生（复用 `not_loaded_throws` 的派生，
    新增失败种类 `DerivedFailure.runtime`，只在 `package:fushi` / `package:fushi_*` 里派生）。来源：显式 `throw`
    一个不在编程错误白名单里的 `Error`（白名单：装载状态、`*UnavailableError` 原生库加载、`UnimplementedError`、
    `AssertionError`），以及 `dynamic` / `Object` 上的 `as`、`dynamic` 上的 `!`。报在边界 `try` 体里的那次访问上；
    嵌套边界只计最内层；边界内外的 `try` 接住了的不计。存量按「文件 × kind」进棘轮，只减不增，逐批清零。
    实现与 6 条规则单测在 `wip/bug5657-boundary-guard`（b4dd64e679，单测 6/6 绿）。还没进 PR #4738，原因是
    账本存量还没盘：143 个边界文件的 analyze 在 dist self-linux 上被 SIGKILL（exit 247），本机排队预计
    193 分钟。没盘存量就登记规则，会把 analyze 打红。
  - **隐式下转型**（`final String s = json['k'];`，`dynamic` 赋给具体类型，没写 `as`）：已解析 AST 里没有对应节点，
    lint 认不出来。根本机制是在 analysis_options 打开 `strict-casts`，让每处隐式下转型都必须写成显式 `as`，
    写成 `as` 之后上面的守卫就能看见。这件事会动到全部挂了插件的包，要单独一批做。
  - **规模口径**：按「从收窄边界可达」算，不按全仓总数算。可达集合的起点是挂了插件的 app 与 8 个工作区包里的
    `on Exception` 边界，`grep` 计 291 处、143 个文件（含注释里的提及；`fushi_srs` 没挂插件，那里有 1 处
    不在守卫范围内）。从这些边界按调用图可达的来源数，由上面的守卫在全量 analyze 里给出，作为账本存量的
    初始值。以前写的「jsonDecode 946 处、显式 throw Error 1256 处」是全仓总数，不能当可达规模用，已删除。
  - **已做（PR #4738）**：复审点名的复习写入转交跨进程回包与请求（`srs_write_relay_channel.dart`，
    `as Map` / 空回包 `StateError` → `decodeSrsWriteRelayMessage` 抛 `SrsWriteRelayException` / `FormatException`）、
    `srs_mining.dart` `_requireMiner` 与 `srs_app_runtime.dart` AnkiConnect 端点的「复习不可用」
    （`StateError` → `SrsUnavailableException`）。
- **[ ] ② 未加自动化测试**：上面那条规则就是守卫，规则单测已在 WIP 分支上；要等存量盘完、规则登记进 PR 之后
  才能勾。类型化解析层的每个入口，还要补「畸形输入抛 `Exception`」的单测。
- **备注**：第 9 轮在三处初始化总出口留下了「先 `on PrefsNotLoadedError { rethrow; }`、再 catch-all」的写法，
  PR #4738 已删掉。原因是重抛的 `PrefsNotLoadedError` 没有人接（main 早已 runApp），只会停在启动画面。三条入口
  改成共用 `AppModel._recordInitFailure`（`@failureOutlet`），任何失败（含原生库加载失败、装载状态编程错误）
  都落到专屏或「初始化失败」屏。ready-check 的计数规则：交给出口的 `try` 必须是终态（返回 `void` /
  `Future<void>` 的具名函数体的最后一条语句），这样的 `try` 按调用方各计一处，出口声明本身不计；不是终态的照常
  按访问计。app_model 的账本按三个调用方登记（24 → 26）。
