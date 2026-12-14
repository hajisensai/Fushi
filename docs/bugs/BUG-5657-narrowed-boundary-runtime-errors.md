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
- **[x] ① 已修复（2026-12-06 存量清零，BUG-5711 收尾，分支 `fix/bug5711-boundary-ledger-zero`）** — 本条在账本归零时才关（2026-12-02 复审：账本还有 app 153 + 包 7 处时
  标 ✅ 与「清完 ratchet 归零、BUG-5657 关掉」的口径相反，改回 🚧）。存量的逐批清理记在 BUG-5711，归零后两条一起关。第四次返工（2026-12-02）账本登记已清空，等收口后的全量重盘
  （BUG-5711「待确认」）exit 0 后两条一起关。
  根本解按「显式 + 隐式」两半，现行规则（`packages/fushi_lints/lib/src/rules/boundary_failures_are_exceptions.dart`，
  派生复用 `not_loaded_throws.dart` 的 `DerivedFailure.runtime`）：
  - **不变式**：`on Exception` 错误边界的 `try` 体里没有一次访问会以运行期 `Error` 失败、穿过边界。按调用图跨库
    派生，只在本仓库手写的库里派生：第三方 / SDK 的 `Error` 是它们的契约（「本仓库」按源路径认，`isRepoSource`：
    pub 缓存里的包——含 `fushi_asr_core` 这类自家上游包——不算）；**生成库**（`generated_source.dart`：文件名
    合生成模式且文件头带生成标记，与门放行 `analyzer: exclude:` 是同一份判据）是生成器的契约，不派生。
  - **显式来源**：`throw` 一个 `Error` 子类型、又不在编程错误白名单里的值。白名单**按类型认**（声明库 + 类名），不按
    类名后缀：装载状态 `PrefsNotLoadedError`；fushi_failures 声明的 `InvariantError` / `ContractError`；原生库加载
    失败 `NativeLibraryUnavailableError`（`package:fushi_failures/src/native_library_unavailable.dart`）的子类型——
    起名 `*UnavailableError`、却不继承它的运行期状态照样算，别的库里同名的冒牌基类也不算；`UnimplementedError`、
    `AssertionError`。`StateError` / `ArgumentError` / `RangeError` 一律算。
  - **隐式来源**（不可信数据上会以 `Error` 失败的操作，按数据来处认）：`dynamic` / `Object` 上 `as` 成具体类型；
    `dynamic` 上的 `!`；JSON 形状映射（值类型是 `dynamic` / `Object?`）与进程外映射（`queryParameters` /
    `environment`，`_externalMaps`）查表结果上的 `!`；外部输入查找 / 解析结果上的 `!`（`tryParse` / `firstMatch` /
    `stringMatch` / `matchAsPrefix`，`_dataLookups`）；JSON 形状列表（`List<dynamic>` / `List<Object?>`）上的定位访问
    （下标、`first` / `last` / `single`、`elementAt`）；`split` 结果上可能越界的定位访问（下标不是字面量 0、`.single`），
    跟着局部变量的**全部**取值（初始化式与每一次赋值，任意一次是 `split` 链就算）与保形链（`toList` / `where` /
    `map` / `skip` / `take` …）走。
  - **支配性校验不算来源**（`_dominated`）：同一函数里有条件支配这次访问、推得出它不会失败的不计——段数原子
    （`parts.length >= 2`、`isNotEmpty`、`parts[parts.length - k]`）与判型原子（`m['k'] is String` 之后的
    `m['k'] as String`）。判据里的变量按**指代**认（`LocalFacts`：已解析元素 / 词法声明），内层块里同名的新变量不算
    被校验；函数里被再赋值过的局部 / 形参，校验作废。
  - **不可信数据的形状边界**：fushi_failures 的 `parseUntrusted`（回调里的取值失败 → `FormatException`）；远端同步
    JSON 的 `parseRemoteJson` 委托它，是同一个边界。**契约数据的形状边界**（PR #4738 第三次返工）：同一 fushi_failures
    的 `parseContract`（同一进程里原生内核的 FFI 回包按协议解码，取值失败 → `InvariantError`，编程错误照常穿过边界），
    SRS 的 `ffsrs_store_sync2` / 物化 / ids 回包一律经它。两者的解码回调交给本仓库函数，不并入调用方的体（见下）。
  - **闭包按是否在调用处同步执行派生**（PR #4738 第三次返工）：交给 SDK（`dart:core` / `dart:collection`，按声明库 +
    名字认）同步回调成员（`map` / `where` / `fold` / `forEach` / `sort` / `List.generate` / `Map.update` 等，
    `not_loaded_throws.dart` `syncCallbackMembers`）、第三方登记成员（`thirdPartySyncCallbackMembers`）与在体内
    同步调用该形参的任何函数（BUG-5748）的闭包体并入调用点所在的体，函数 / 构造 tear-off 算一次访问，往外找
    `try`、支配性校验、局部变量的写都穿过它；异步 / 生成器闭包与交给异步 API 的回调不算。
  - **原生状态码**：所有原生库只有一处定性——fushi_ffi_view 的 `NativeCalls.classify`（合入 develop 的统一返回码
    通道后，fushi_compute 自己的 `FfcStatus` / `throwFfcStatus` 已删）：badInput 与调用方经 `inputStatuses:` 声明的
    码 → `NativeInputRejected`（`FormatException`）、ioError → `NativeIoFailure`（`FileSystemException`）、cancelled →
    `NativeCallCancelled`、nullArgument / invalidArgument / bufferTooSmall → 抛 `ContractError`、crate 自己的码段
    （≤ -200）→ 交给绑定翻成域失败、其余 → 抛 `InvariantError`。守卫并进 develop 的
    `fushi/test/build/ffi_guard_first_guard_test.dart`（`raw_status_branch_scan.dart`）：按 AST 查「判过原始码之后
    自己抛、或调返回 `Never` 的 helper」。
  - **失败出口 `@failureOutlet`**（fushi_core）：唯一允许的 catch-all 形状，子句体只有一句对出口的调用、`try` 是返回
    `void` / `Future<void>` 的具名函数体的最后一条语句；现存唯一出口 `AppModel._recordInitFailure`。计数归
    `fushi_preferences_via_prefs_core` 的 ready-check：这样的 `try` 按调用方各计一处，出口声明本身不计。
  - **账本**（只减不增）：`packages/fushi_lints/lib/src/ledger/boundary_failures_are_exceptions.dart`，纳入时 457 处 /
    105 文件（BUG-5711 记逐批进展与按类剩余）。
  - **管不到的**：没写 `as` 的隐式下转型（已解析 AST 里没有节点，要靠 `strict-casts`，BUG-5710）；解析树世界没有
    静态类型；虚分派只按静态目标派生；被调方把回调再转交给非登记函数的只派生一层（BUG-5748 已修：同步高阶
    函数按体派生、第三方按登记表）。
- **[x] ② 自动化测试（随账本归零一起关）** — 规则单测
  `packages/fushi_lints/test/boundary_failures_are_exceptions_test.dart`（13 条）：下游 `StateError` 报在边界访问上；
  直接 throw / 强转；白名单与有类型担保的强转不报；不可信形状操作报、有类型的不变式不报；写法变体（`var`、保形链、
  JSON 列表、被再赋值的 `split` 局部）报；被再赋值 / 内层同名遮蔽 / 判后再写的段数守卫报；判过段数的 `split` 不报；
  判过型的强转与判过长度的 JSON 列表不报；`*UnavailableError` 按名字不进白名单；catch-all 与内层 try 接住不报；
  async 只在 await 时报、嵌套只计最内层；跨库派生本仓库包、不派生第三方包；生成库不派生、冒名的手写 `*.g.dart`
  照样派生。账本由门（`packages/fushi_lints/tool/gate.dart`）与 analyze 的 `_stale_allowance` 守着与现状相等；
  `fushi/test/build/ffi_guard_first_guard_test.dart`（含「判码后调返回 `Never` 的 helper」坏例）与
  `packages/fushi_ffi_view/test/native_call_test.dart`「classify」组；引擎单测
  `packages/fushi_engine/test/srs/ankiconnect/srs_ankiconnect_handler_test.dart`「复习库不可用」组。
- **备注**：第 9 轮在三处初始化总出口留下了「先 `on PrefsNotLoadedError { rethrow; }`、再 catch-all」的写法，
  PR #4738 已删掉。原因是重抛的 `PrefsNotLoadedError` 没有人接（main 早已 runApp），只会停在启动画面。三条入口
  改成共用 `AppModel._recordInitFailure`（`@failureOutlet`），任何失败（含原生库加载失败、装载状态编程错误）
  都落到专屏或「初始化失败」屏。ready-check 的计数规则：交给出口的 `try` 必须是终态（返回 `void` /
  `Future<void>` 的具名函数体的最后一条语句），这样的 `try` 按调用方各计一处，出口声明本身不计；不是终态的照常
  按访问计。app_model 的账本按三个调用方登记（24 → 26）。
