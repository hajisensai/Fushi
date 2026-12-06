## BUG-5711 · fushi_boundary_failures_are_exceptions 账本存量逐批清零（457 → 0，已全量重盘确认）
- **报告**：2026-12-01（架构重构 prefs-core 跟进 PR #4738，BUG-5657 守卫纳入时盘出的存量）
- **真实性**：✅ 真问题（存量）。`fushi_boundary_failures_are_exceptions` 纳入时，按「从 `on Exception` 错误边界按
  调用图可达」盘出 457 处、105 个文件（账本 `packages/fushi_lints/lib/src/ledger/boundary_failures_are_exceptions.dart`）：
  下游调用 447、不可信数据强转 8、直接抛 `Error` 2。每处是边界 `try` 体里一次会以运行期 `Error` 失败、穿过边界的访问。
  存量集中在少数咽喉点（盘点时按目标计）：`AppModel.database`（`fushi/lib/src/models/app_model.dart` `_database`
  getter 没开库就抛 `StateError`）43 处、`_isCurrentRoute` 13 处、`readSrsCollection` / `requireSrsCollection` /
  `requireSrsStore` 15 处、偏好 getter（偏好核心解码处的强转）若干。
- **[x] ① 已修复（2026-12-06 账本与现状同为零，分支 `fix/bug5711-boundary-ledger-zero`）** — 逐个咽喉点定性后按根因改，不逐个调用点改：
  - 表达**编程错误**（生命周期误用、参数违约，例如没开库就取 `database`）：改成一个专门的编程错误类型，进规则的
    编程错误白名单（`packages/fushi_lints/lib/src/rules/not_loaded_throws.dart` `isRuntimeError`，按类型认，不按
    名字字面量），调用点的计数随之消失；
  - 表达**运行期状态**（库不可用、对端没回、数据不符合预期）：改抛领域 `Exception`；
  - 不可信数据：收进类型化解析层（形状不符抛 `FormatException`）。
  每降一批，账本对应的数字同步调小（门只许减不许增，analyze 会在过期额度上报 `_stale_allowance`）。
- **[x] ② 自动化测试** — 规则与账本本身就是守卫（规则单测 `packages/fushi_lints/test/boundary_failures_are_exceptions_test.dart`）；
  每个咽喉点改完补「畸形输入 / 运行期状态抛 `Exception`」的单测。
- **备注**：本条是 BUG-5657 的后续清理；BUG-5657 的机制（守卫 + 只减不增的账本）已关。
- **进展（PR #4738 第二批，2026-12-01）**：app 存量 459 → 184 处（76 文件），包内 7 处沿用纳入时盘点（本机包 analyze 排队
  预计 50+ 分钟未跑，见 PR）。按类做了这些机制，不逐个调用点改：
  - **失败分类声明类型**：新包 `packages/fushi_failures`（零依赖、最底层，所有包都能用）承载 `InvariantError` /
    `ContractError` / `NativeLibraryUnavailableError`，守卫按声明库 + 类名认编程错误；`StateError` / `ArgumentError`
    不进白名单。
  - **偏好类型化读取**：`PrefStore.getPref` 返回 `Object?`，读取一律 `prefOf<T>` / `prefOrNull<T>`（`PrefCodec.typed`：
    类型不符落默认值），约 490 处 `getPref(...) as T` 改写，`AppModel._getPref` 删除。
  - **原生状态码单一映射**：当时是 fushi_compute 自己的 `throwFfcStatus`；第四次返工合入 develop 后改由全库共用的
    `NativeCalls.classify`（fushi_ffi_view）定性，见 BUG-5657。
  - 显式抛出逐个定性（生命周期 / 参数契约 / 内核输出畸形 → 编程错误类型；文件 / 源数据 / 运行时状态 → 领域
    `Exception`），连带把「拿 `StateError` 当信号再翻译」的调用方（AACS 中继、TS 解复用、排行榜私钥）改成直接抛 /
    接领域异常。
- **进展（PR #4738 第一次返工，2026-12-02）**：合入 develop 后重盘，app 184 → 153 处（68 文件），包内 7 处（3 文件）
  仍沿用纳入时盘点（本机 `dart analyze` 排队预计 40～50 分钟，包内未重盘）。本轮的机制：
  - **规则认支配性校验**（`not_loaded_throws.dart` `_dominated`）：`split` 段数守卫、判型后强转（`m['k'] is T` 之后
    的 `m['k'] as T`）、守过长度的 JSON 列表不再算来源；同时补上绕过写法（`var` 局部、`split().toList()[i]`、
    `List<dynamic>` / `List<Object?>` 的下标与 `first` / `last` / `single`）。规则文档写明了。
  - **不可信数据的单一形状边界**：fushi_failures 的 `parseUntrusted`（回调里的取值失败 → `FormatException`），
    develop 的 `parseRemoteJson` 改为委托它，同步 JSON 与其它外部 JSON 是同一个边界。
  - **fushi_compute 单一映射收口**：所有非 ok 状态码只经一处映射（invalidArgument → `ContractError`），取消只剩
    一种类型（当时的 `throwFfcStatus` / `FfcCallCancelled`，第四次返工并进 `NativeCalls.classify` /
    `NativeCallCancelled`，守卫并进 `ffi_guard_first_guard_test.dart`）。
  - 显式抛出：有声书定位越界 → `AudiobookLocatorOutOfRange`（领域 Exception）；下载重试次数 → `ContractError`；
    排行榜标量补零 / Fushi Card 模板缺脚本 → `InvariantError`；下载设备未选 → `VideoDownloadBackendUnavailable`。
- **进展（PR #4738 第二次返工，2026-12-02）**：集成方按 BUG-5657 方案 a 拍板「本 PR 一次清完、账本归零再关」。本轮做了
  机制侧的复审项，账本数字未动：
  - fushi_compute：通用状态码在任何域都是同一种失败（archive 的 ioError / cancelled 不再映射成自己的失败枚举；域码经
    单一映射的域失败回调（现为 `NativeCalls.classify` 交回绑定的 crate 码）；crypto 的 syncIoError 走同一入口；AACS 解码结局改成 `AacsUnitOutcome`），
    单一映射守卫改按 AST。
  - 规则的局部变量按指代认（`LocalFacts`）：`split` 来源跟全部取值、守卫按元素认且判后被再写的作废。这会让存量里
    「被再赋值的 split 局部」「被再写的守卫」新算成来源，账本按下一次 app 全量 analyze 重盘。
  - **存量清理没有开始**：本机与 dist 的 analyze 队列预计 77～108 分钟（`flutter analyze --no-pub` 外包到 self-linux 一次
    被 SIGKILL，exit 247），拿不到逐处证据链与清理后的计数；账本必须与现状逐文件相等，不能盲改。清理要在能跑 app 全量
    analyze 的会话里按下面的类做，每类做完重盘一次。
- **进展（PR #4738 第三次返工，2026-12-02）**：app 153 → 43 处（26 文件）。这次是 app 全量 analyze 从真实路径跑的
  （`FUSHI_HEAVY_ANALYZE_VIA=off`，见 BUG-5751），结果是全 app 没有额度外的新来源。包内也重盘了（改动包 + 有额度的包，插件按现源码重编）：7 → 6 处（2 文件），`admin_api` 归零，`source_library_scanner` 新查出的 2 处已修。
  本轮按类做的机制：
  - 交给 SDK 同步回调成员的闭包体并入调用点所在的体（BUG-5748 的前一半）。集合字面量里的 `if` 也算支配性校验。
  - 新增 fushi_failures 的 `parseContract`：契约数据（内核 FFI 回包）取值失败 → `InvariantError`。SRS 内核回包统一经
    它解码，包括 `_sync2` 的 identity / collection_info / study / read view、register_kernel 的物化 / 批量 / land，
    以及 sync2 冲突回包。SRS 里表达「内核与 Dart 对不上」的 22 处 `StateError` 改为 `InvariantError`。
  - 外部 / 持久化数据经 `parseUntrusted`：阅读器 WebView 选区消息、库里存的 EPUB 章节 / 目录 JSON、偏好里的候选
    地址列表、有声书 / SRT 音频路径列。其余可选字段一律按类型取。
  - 显式抛出定性：目录锁、qBittorrent 地址、下载后端拒收（新 `VideoDownloadBackendRejected`）、AACS 关闭赛跑
    （`AacsMediaSessionClosedException`）。
- **进展（PR #4738 第四次返工，2026-12-02）**：账本登记清空（`ALLOWANCES-BEGIN/END` 之间为空）。下面「剩余」两节
  列的类全部按类做完；BUG-5748 的按体派生与第三方登记表让派生多看见了一批闭包里的来源（a13 盘出 app 34 处，a14 剩
  app 10 处 / 包 2 处），一并按类收口：
  - 外部 JSON 一律经 `parseUntrusted` 或按类型取：mokuro、plex（列表字段、PIN / 用户 / 资源回包）、lrclib、词典条目 /
    fushidicts 模型、视频获取视图、comico、TTS 缓存、漫画音频渲染、远端库缓存、互联配对回包 / 助手信封 / 远程查词、
    词典弹窗元数据合并、web_core 网文会话；持久化偏好（阅读器 / 词典字体 css、自定义动作、srs 卡片颜色）按类型取。
  - 契约数据经 `parseContract`：srs 备份包的单元、迁移清单、阅读器引擎清单、srs 浏览 / sync2 冲突回包、web_core 帧头与
    ingest / extract 回包。
  - 服务端 CLI 参数改 args 的 `option` / `flag`；备份的偏好选择 SQL 改 `row.read<T>`，声明错误抛 `ContractError`。
  - 显式抛出定性：参数违约（`ffc_hash`、`fsrs_engine`、audiobookshelf 字幕书）→ `ContractError`；阅读器引擎包、web_core
    会话已关 / 快照失败 → `InvariantError`；网文抽取失败 → `FormatException`；有声书文件名拒收 →
    `FileSystemException`；Galgame 游戏内查词的关卡未确认 → 新 `GalLookupDismissUnacknowledged`（`Exception`）。
  - 派生只进本仓库源：`not_loaded_throws.dart` 新增 `isRepoSource`，pub 缓存里的上游包（如 `fushi_asr_core`）与第三方
    一样按契约看待，不派生。
  - **待确认**：收口后的全量重盘（包 `pcf-p15`、app `pcf-a15`，真实路径、插件按现源码重编）提交时还在 heavy 队列里，
    账本为零以它的 exit 0 为准；确认后 ① ② 打勾并关本条与 BUG-5657。
- **进展（PR #4738 第五次返工，2026-12-02）**：规则改成按 catch 类型判被调方接住了什么（BUG-5748 收尾）后，app 全量重盘
  （`FUSHI_HEAVY_ANALYZE_VIA=off dart tool/heavy.dart --here --cap-mb=18000 -- flutter analyze --no-pub`，插件按现源码重编）
  先盘出 1 处（`migration_manifest.dart` 的 `rs.first.values.first`，已改按形状取、形状不符抛 `InvariantError`），修后
  `No issues found!` exit 0——**app 侧归零已确认**。包侧 `dart analyze --fatal-infos`：fushi_lints / fushi_srs exit 0；
  fushi_engine 在 12000 MB 上限下 OOM（不是结论），engine / server / audio / compute / web_core / dictionary / ffi_view /
  failures / core 的重盘未跑完。包侧全部 exit 0 后 ① ② 打勾、本条与 BUG-5657 一起关。
- **剩余（按类，2026-12-02 app 全量盘点，app 43 处 / 包 6 处，来源按文件计）**：
  - 外部 JSON 解码收进 `parseUntrusted` 或按类型取：
    - `fushi_web_core` `web_novel_session.dart`（7 处取值，另有 3 处显式 `StateError`，见下）；
    - `mokuro_payload.dart`（10）；
    - `plex_tv_auth.dart`（8）；
    - `fushidicts_models.dart`（8）、`dictionary_entry.dart`（5）；
    - `video_acquisition_view.dart`（5）；
    - `comico_magazine_comic_quirk.dart`（2）、`tts_audio_cache.dart`、`manga_audio_render.dart:434`、
      `remote_library_cache.dart:107`（`slot.value as T`）。
  - 服务端 CLI 参数（`media_server_commands.dart` 的 `sub['x'] as String/bool`，9 处）：改用 args 包的类型化取值
    （`ArgResults.flag` / `option`）。
  - 本进程 SQL 结果（`backup_service.dart` 的 `row.data['c'] as int` 3 处、`migration_manifest.dart` 4 处）：改用
    drift 的 `row.read<T>` 取值，或经 `parseContract`。
  - 显式抛出待定性：
    - `backup_service.dart` `prefSelectionSql` 3 处（声明错误 → `InvariantError`）；
    - `web_novel_session.dart` 3 处（会话已关 / 原生返回失败 → 领域 Exception）；
    - `ffc_hash.dart:739`（`ArgumentError.value` → `ContractError`）。
  - Galgame Hook 域 `gal_ingame_lookup_controller.dart:1598`（先按 `docs/agent/galgame-hooking.md` 走）。
  - 接收方一侧只有一套机制：develop 的 `fushi_no_state_error_receiver`（BUG-5724，账本
    `packages/fushi_lints/lib/src/ledger/no_state_error_receiver.dart`）。
    - 抛出方把 `throw StateError` 改成领域 `Exception` 时，同一提交里把那份账本里接它的接收方改接具体类型，账减一行。
    - 改成 `InvariantError`（继承 `StateError`）的，接收方照旧接得住，账不动。
    - 本条不另设接收方守卫。
- **剩余（按类，第二批时的记录）**：
  - SRS 内核应答（`srs_db_store.dart` `_sync2` 返回的 JSON 形状映射上的 `!` / `as`，首见证 50 处）：要给内核应答一层
    类型化解码（独立的应答类型，形状不符是内核契约破坏 → `InvariantError`），不能给 `Map` 加通用扩展——那会把外部
    JSON 的运行期失败也当编程错误。
  - 外部 JSON / 映射强转（`jsonDecode(...) as List`、`m['k'] as T` 等，分散在 sync / 阅读器设置 / TTS 选角 / 远端库缓存）：
    收进类型化解析层，形状不符抛 `FormatException`。
  - `split` 结果定位访问（`/proc/self/stat` 字段、`database.dart` 版本串、光盘路径段）：改成带校验的解析函数。
  - 还在用 `StateError` / `RangeError` 表达运行期状态的少数点（`audiobook_controller.dart` 定位越界等）与
    Galgame Hook 域的 `gal_ingame_lookup_controller.dart:1598`（改它前要先按 `docs/agent/galgame-hooking.md` 走）。
- **进展（PR #4679 复审返工，2026-12-02）**：账本写着「归零」，但 develop 与本分支同一份代码上
  `dart analyze packages/fushi_engine/lib/srs/ankiconnect/srs_ankiconnect_handler.dart packages/fushi_engine/lib/srs/srs_profile_link.dart`
  仍报两处（规则一次只报每个边界的第一个来源）：`_ownCollection → srsTrustedJoins` 的 `j['from']! as String`（已改成
  `case final String` 模式）、AnkiConnect `_dispatch` 一串。`_dispatch` 下游已改：`guiBrowse` 的 `q as String?`（校验一次、
  之后只用校验过的值）、`_apiReflect` 的 `actions as List`（按模式收下）、`_parseNote` 的 `deckName as String`（先判型）、
  `anki_find` / `anki_dupes` 内核回包（经 `parseContract`）。规则接着报的是 `_prepareAll` 里按构造保证合法的定位访问
  （`out[i]`，同一函数里还有 `norms[k]`、`dupAt[i]!`、`r as _PreparedNote`）：要把「候选 → 结果」改成按位置的类型化结构
  （不靠下标对齐），之后还要重跑 analyze 看这条边界下游是否还有别的来源；不在这一轮复审的范围里，留在本条。
- **进展（2026-12-06 收尾，拍板台 design-bug5657-typed-decode，分支 `fix/bug5711-boundary-ledger-zero`）**：在 develop
  `837b3bf5ca` 上带 `FUSHI_LINTS_SOURCES_OUT` 本机重盘全部挂插件的包（`dart tool/heavy.dart -- dart analyze ../packages`，
  插件在本机跑、诊断带全部来源），剩下的正是 PR #4679 复审记的 AnkiConnect `_dispatch` 一条边界，来源全部同一类：
  **用 `List<Object>` 装「结果或错误」的并集、再靠平行表下标对齐**（`Object` 元素类型没有静态担保，`out[i]`、
  `r as SrsNoteView` 都算不可信形状操作）。按类收口：
  - `_prepareAll` 改成每条候选一个 `_PrepSlot`（各阶段写自己的槽位，结局在 `outcome` 一处收口），返回 sealed
    `_Prepared`（`_PrepareAccepted` 带候选 / 规范形 / 原始笔记，`_PrepareRejected` 带错误）；`_addNotes` 不再传
    `candidates` / `norms` 平行表、不再 `raws[i]` 取原始笔记；规范化批量条数不符抛 `InvariantError`。
  - `_notesByNums` 返回 sealed `_NoteByNum`（`_NoteFound` / `_NoteNotFound`），`_editTags` 按模式取，不再 `as`。
  - 下一层来源 `SrsDbStore.browseCommand` 收到非浏览会话命令的 `ArgumentError`：远程入口在
    `srsRemoteKernelCommand` / `SrsCollectionOp.browseCommand` 解码处已按内核目录拒收，走到这里只能是本机调用方违约 →
    `ContractError`（仍是 `ArgumentError` 子类，现有断言不变）。
  - 收口后同一命令重盘：包侧 `fushi_boundary_failures_are_exceptions` 零条、来源转储文件没有生成（零来源）。app 侧
    由 PR 快门的 `flutter analyze`（同一插件）逐 PR 守着，账本 `ALLOWANCES-BEGIN/END` 之间为空；合并任务的全量
    `flutter analyze --no-pub` 照常跑一次。
