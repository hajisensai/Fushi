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
  - **守卫**：fushi_lints 新规则（暂名 `fushi_untrusted_decode_typed`）：① 解码结果（`jsonDecode` / `json.decode` /
    `JsonDecoder.convert` / `MethodChannel.invoke*` 返回值 / `MethodCall.arguments`，按 `local_value_flow` 的局部
    数据流派生）上的 `as` / `!` / `[]` / `.first` 报出，只认解析层文件不计；② 收窄边界 try 体按调用图（复用
    `not_loaded_throws` 的跨库派生）可达的 `throw` 静态类型是 `Error` 且不在编程错误白名单（装载状态、
    `*UnavailableError` 原生库加载、`UnimplementedError`、`AssertionError`）里的报出。存量按「文件 × kind」
    进棘轮只减不增，逐批清零。
  - **规模（2026-12-01 盘点）**：生产代码 `jsonDecode(` 946 处 / 596 个文件，`fromJson(` 1233 处 / 403 个文件，
    `invokeMethod` 539 处 / 112 个文件；显式 `throw StateError/ArgumentError/RangeError/…` 1256 处；收窄边界
    278 处 / 135 个文件。跨 app / fushi_core / fushi_engine / fushi_server / fushi_anki，按根规则上拍板台分批
    （拍板台 `design-bug5657-typed-decode`）。
  - **已做（PR #4738）**：复审点名的复习写入转交跨进程回包与请求（`srs_write_relay_channel.dart`，
    `as Map` / 空回包 `StateError` → `decodeSrsWriteRelayMessage` 抛 `SrsWriteRelayException` / `FormatException`）、
    `srs_mining.dart` `_requireMiner` 与 `srs_app_runtime.dart` AnkiConnect 端点的「复习不可用」
    （`StateError` → `SrsUnavailableException`）。
- **[ ] ② 未加自动化测试** — 上面那条 lint 规则本身（含变异实测）即守卫；类型化解析层各入口补「畸形输入抛
  `Exception`」的单测。
- **备注**：第 9 轮在三处初始化总出口留的「先 `on PrefsNotLoadedError { rethrow; }`、再 catch-all」已在 PR #4738
  删掉：重抛的 `PrefsNotLoadedError` 没有人接（main 早已 runApp），只会停在启动画面。三条入口改成共用
  `AppModel._recordInitFailure`，任何失败（含原生库加载失败、装载状态编程错误）都落专屏 / 「初始化失败」屏，
  三处 catch-all 按生命周期门进 ready-check 账。
