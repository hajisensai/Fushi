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
- **[ ] ① 未修复** — 根本解：给「运行期失败」与「编程错误」一个可检的边界——在 fushi_lints 里加一条规则：
  从收窄过的 `on Exception` 边界的 try 体可达的 `throw` 若静态类型是 `Error`（且不是装载状态 / 宿主缺席这类
  由 not_loaded_throws 管的编程错误），按调用图报出；存量按文件登记进棘轮只减不增，再逐个改抛 `Exception`。
  波及面跨 app / fushi_core / fushi_engine / fushi_server，按根规则上拍板台分批。
- **[ ] ② 未加自动化测试** — 上面那条 lint 规则本身（含变异实测）即守卫。
- **备注**：第 9 轮同时把三处初始化总出口（`AppModel.initialise` / `initialiseForDictionaryPopup` /
  `initialiseForSrsWriteHost`）保持为「先 `on PrefsNotLoadedError { rethrow; }`、再 catch-all 记 `_initError`」：
  原生库加载失败（`*UnavailableError extends Error`、`DynamicLibrary.open` 的 `ArgumentError`）必须落到
  「初始化失败」专屏，不能变成未处理异常停在启动画面（原生库无回退守卫的登记项）。
