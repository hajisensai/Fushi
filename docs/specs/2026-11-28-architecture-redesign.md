# 全仓架构重构总方案（2026-11-28）

起因：用户要求重新设计互联、CLI、媒体存储、存储显示以及其余一切该重构的部分，解决性能、可维护性和设计问题，不打补丁。

依据：20 个域的只读审计，每域一个独立反驳核验，共 142 条发现，核验没有驳回任何一条（约一半判「部分成立」，方案以核验修正版为准）。逐条的证据 `file:line`、机制、方案、风险在 [docs/reviews/2026-11-28-architecture-audit/](../reviews/2026-11-28-architecture-audit/)，本文只写归并后的结构与顺序，条目用 `域/发现 id` 引用。

§5 汇总执行进度，§6 起保留各轮当时的结论。草稿 PR 的合入和发布状态以仓库记录为准。

## 1. 十个反复出现的机制

142 条发现归到十个机制上。按类解决的意思是修这十个机制，而不是修 142 处。

| # | 机制 | 表现 | 根本解 |
|---|---|---|---|
| M1 | 同一事实没有单一登记源 | 偏好键属性 7 处以上清单；受管目录 5 处；路由 / 鉴权豁免 / 能力位三张表；一个操作写三遍；原生 crate 约 20 处接线 | 每类事实一张声明表，其余全部从它派生；穷举由类型保证 |
| M2 | app 与 `fushi_server` 各写一套 | host 装配、host 生命周期、来源扫描器、下载运行时、查词管线、admin 路由、CLI 框架、自更新 | 能力实现进 `fushi_engine`，宿主只注入端口；钩子三态（已接 / 不适用 / 未接）用类型表达 |
| M3 | 上帝对象 | `AppModel` 1.7 万行、阅读器 State 3.3 万行、视频播放页 2.8 万行、漫画页 1 万行、下载管线 6070 行、`FushiSyncServer`、`InterconnectSyncBackend` | 按职责拆成自带状态的对象，页面与宿主只做装配 |
| M4 | 隐式状态机 | 阅读位置 12 处直接写、换集 97 处代次比较、有声书控制器约 20 个布尔旗、四套 seek 落地启发式 | 纯 Dart reducer 加 sealed 事件，状态只有一个所有者 |
| M5 | 镜像状态靠手动失效 | 切 Profile 五张刷新清单、SRS 手动递增修订号、能力位 6 处各自缓存、视频库页自拼投影 | 源头发类型化变更流，镜像订阅或现读 |
| M6 | 持久化模型本身分叉 | 库里存绝对路径；状态塞在偏好表；有声书两套实体；漫画进度两张表；视频进度写 4 处；下载两套任务系统 | 改模型：逻辑路径、专用状态表、单一实体、单一进度仓 |
| M7 | 用源码文本守卫兜结构 | 上千个 grep 守卫，还为此长出词法器和元守卫 | 能由类型 / 构造器 / analyzer lint 保证的改成由它们保证，守卫只留真正跨语言的 |
| M8 | 性能通病 | 任一偏好写入重建整个 app；存储页全树扫描；UI isolate 上同步 FFI / IO；每调用起一个 isolate；轮询扇出 | 按键信号、区域快照、常驻 worker、事件代替轮询 |
| M9 | FFI 与原生构建各写一套 | 每个 crate 自定 C ABI 约定、7 份加载器、约 45 份构建脚本 | 共用 ffi 核心 crate、一个加载器、一张 crate 登记表 |
| M10 | 跨边界协议没有定义 | 阅读器 / 漫画 / 查词弹窗的 JS 桥、平台通道、Worker 线协议、种子状态字符串、按正则解析 Rust 报错 | 单一协议声明，两侧代码由它生成或校验 |

## 2. 工作流

每个工作流是一组必须一起设计的发现。标 **拍** 的含持久化 / wire / 用户可见变化，开工前要先拍板（§4）。

### A. 互联 host（interconnect-host）

- **A1 声明式端点表**：`InterconnectHostModule` 给出 `List<InterconnectRoute>`，每条声明方法、路径、信任级（含 `pairingBootstrap`）、传输要求、handler；能力位由模块给出。`FushiSyncServer` 只剩分发、判门、拼能力文档三个循环。先把 `/api/capabilities` 全表做成逐字节快照，再逐类迁移，最后删 `_handleRequest` 的分支链、`_kPublicRoutes`、能力位手拼段。加通用守卫禁止新增手写 `reqPath` 分支。（host-route-registry-split）
- **A2 调用者身份**：中间件解析一次 sealed `InterconnectCaller` 放进 request context，判门顺序固定；凭据源故障回 503 而不是 401。已有端点保留原状态码与 body。**拍**（caller-identity-trust-gates）
- **A3 能力位即模块存在**：`FushiLibraryHostService` 按功能拆成模块，装配期依赖全部 required，不齐不注册；运行时开关留在 `capability()` 现算。逐键保留「false」与「缺键」两种形态。（capability-from-type-test、capabilities-client-schema）
- **A4 宿主装配**：不可变 `FushiHostAssembly`，钩子是 sealed `HostSlot`（已接 / 不适用 / 未接），`server-parity-gaps.md` 的钩子表由它生成。`InterconnectHostRuntime` 收编 P2P 挂接、配对落库、凭据加载。`EngineHostBindings` 一次安装、每个 isolate 入口显式调用。（host-assembly-nullable-hooks、host-lifecycle-runtime-fork、engine-global-host-bindings）

### B. 互联 client 与同步（interconnect-client）

- **B1 同步种类登记表**：`fushi_engine/lib/sync/kinds/` 的 `SyncKind` 描述表，host 的路由分派与 client 的编排都从它派生；通道拆成同步语义（`LiveHost` / `FileStore`）和资产层（`AssetStore`）。（sync-kind-registry-missing）
- **B2 清单类内核**：`ManifestKind<M>` 加统一 runner，runner 负责错误边界与锁边界。云端标签同步是功能扩展，单列拍板。**拍**（manifest-kind-kernel）
- **B3 进度类内核**：`RegisterSyncKernel<V>` 先覆盖书 / 播放位置 / 章级三份 live 实现，云通道作为不支持前置条件写的远端接入；基线维度键不迁。（register-three-way-kernel）
- **B4 唯一传输层**：`InterconnectSyncBackend` 内部先改走 `InterconnectHostChannel`，再按域拆成薄 endpoint 客户端。能力探测收成 `HostCapability` 枚举加一份缓存。（interconnect-transport-triplicate、capability-registry）
- **B5 host 身份**：`HostIdentity` 值类型，读时归一；连上后拿到真实 hostId 再在一个事务里补行并迁移词典元数据、profile 键与基线槽，不自造 id。**拍**（host-identity-recipes）
- **B6 同步计划**：`SyncPlan` 由 `dependsOn` 与类型化阶段产物拓扑排序，`SyncStageRunner` 统一错误边界。（sweep-plan-as-code）
- **B7 备份合并复用内核**：每种 kind 迁过去时与现有 SQL 结果对照后再删 SQL。（backup-merge-reimplements-sync）

### C. 操作目录与 CLI（cli-ops）

- **C1 `OpSpec`**：路由 handler 与描述合并成一个声明；`CtlServer` 与 `OpInvoker` 共用 `OpArgs.parse`。CLI 的 flag、位置参数、别名是用户脚本面的契约，保持不变，手写命令只引用 `OpSpec` 常量。HTTP 未知参数先告警不拒绝。（op-triple-declaration、spec-validation-bypassed-on-http、stringly-route-refs-and-name-regex-guard）
- **C2 服务端 admin 改路由表**：共用 shelf 分发器，`OpSpec` 加 raw 变体给上传、流式代理、文件下载；删 `_forward`。迁移前录现有回包。（server-admin-hand-router-plus-forward-shim）
- **C3 跨宿主能力只写一份**：`build<Cap>Ops(host)` 放引擎，app ctl / server admin / 互联 host 共用，先做订阅。回包取并集形状，只增不减。**拍**（capability-routes-three-hosts）
- **C4 一个 CLI 框架**：`CtlTransport` 三个实现，命令表编译期共享，退出码取值不变，帮助文本双语。**拍**（two-cli-frameworks）
- **C5 门**：模块门由分发层执行；只读门下沉到存储写入层，UI / 后台 / ops 共用。（cross-cutting-gates-in-handlers）
- **C6 撤销**：`ConditionalRestore` 按后端注入（数据库同事务 CAS、偏好带版本写、Rust 子系统由内核提供条件写），声明 `ownedFields`。（undo-read-compare-write-toctou）

### D. 存储：路径、受管区域、占用（media-storage、storage-display）

两个域审出的「受管目录登记表」是同一件事，合并做。

- **D1 `StorageArea` 登记表**：引擎层值类型（id、根、相对路径、旧名、类别、生命周期、是否随数据根迁移），app 与服务端各自在装配期登记。数据根迁移白名单、存储类目、内容对账、证据豁免、`ServerPaths` 全部从它派生。区域所有者负责枚举条目、给出条目级可删性和删除原语。（managed-area-registry、storage-area-registry、cleanup-policy-scatter、scanner-rederives-owner-paths）
- **D2 逻辑路径 `StoredPath`**：库里存「根 id + 相对路径」，wire 形态用固定前缀的 URI 风格以免与盘符撞形；`content://`、`http(s)` 原样保留；用户命名的外部库根可重映射。换数据根、备份恢复、服务端换挂载点都不再改库。前置项：备份格式显式版本与向下兼容策略。**拍**（absolute-path-persistence、backup-restore-rebase-fork、server-no-path-relocation、picked-video-copies-support-root）
- **D3 受管文件账本**：`managed_files` 加 `managed_file_refs`，引用计数为 0 转待删，由单一回收器删除；对账扫描保留但降频。**拍**（ownership-by-prefix-and-fullscan-gc）
- **D4 占用快照服务**：单一后台扫描，按区域分层快照，按区域失效；设置页、ctl、服务端 admin 消费同一份报告。不迁 Rust（IO 型，无实测依据）。（full-walk-no-cache、three-surfaces-diverge）
- **D5 专属临时根**：`appScratchDirectory(purpose)`，桌面端独占子目录；移动端保留系统托管语义。（unowned-temp-root）

### E. 媒体库模型（library-model）

- **E1 扫描引擎进引擎**：先拆 `source_library_scanner.dart` 对 UI、i18n、pdfrx 的依赖，纯判据先下沉，其余做成端口。（dual-scanner-fork）
- **E2 `SourceKindSpec`**：只含领域属性，缺失策略按宿主取值；UI 能力表留在 app。（kind-registry）
- **E3 `source_entries` 表**：来源与条目的成员关系一张表，设备本地，排除出 Profile 快照 / 同步 / 备份。**拍**（source-membership-table）
- **E4 视频入库单一入口**：按身份类别分 `admitLocalFiles` / `admitDiscTitles` / `admitRemoteReferences`，共用事务落库。（video-intake-single-entry）
- **E5 入库后增强队列**：持久作业表，宿主各起一个 worker；增量单位是归组单元。**拍**（enrichment-owned-by-ui-and-no-incremental）
- **E6 有声书种类**：正式种类还是书的附加能力，二选一。**拍**（audiobook-ingest-two-models）

### F. 偏好、启动与全局状态（startup-appmodel、database）

两个域对偏好的发现重叠，合并做。

- **F1 `PrefKey` 登记表**：`fushi_core` 里每个键声明类型、默认值、正交策略（随 Profile、可同步、进备份、凭据、设备本地）、类别（设置 / 状态）、动态键族。各通道名单由它派生，派生结果与现行名单一致后才删旧名单。存量键名不改。（pref-key-registry、pref-key-scope-scattered-lists、table-fate-registry）
- **F2 `PrefsCore`**：进程内唯一已解码缓存，作品叠加层是它上面的视图；按「生效值变化」发按键信号。（pref-mirror-caches）
- **F3 去掉全局广播**：`prefProvider(PrefKey)` family；根 `FushiReaderApp` 只 watch 派生 provider，副作用改 `ref.listen`；页面逐页迁移后加守卫。（global-pref-broadcast-rebuild、pref-global-broadcast）
- **F4 偏好快照替换事件**：切 Profile、设置同步导入、弹窗热复用、作品叠加层进出、备份恢复都发同一个事件，镜像登记后订阅。（profile-switch-mirror-refresh-list）
- **F5 状态搬出偏好表**：第一步按键类别决定是否抬 `prefs_version`；第二步迁专用表。**拍**（prefs-table-as-state-store）
- **F6 `DatabaseSession` 与启动任务表**：绑库资源在 session 上登记、逆序关闭；启动改成声明式任务表，三个入口是同一张表的子集，runner 统一面包屑、打点、超时；一次性迁移进引擎，app 与服务端共用。（db-bound-lifecycle-manual-teardown、startup-imperative-await-chain、inbound-intent-queues-in-root）
- **F7 拆 `AppModel`**：按域拆成 provider 装配的服务，每批删干净旧委托。（appmodel-god-object）
- **F8 数据库层**：索引用 `@TableIndex` 声明；当前 schema 快照加「最老 fixture 升级后与新装库等价」守卫；开库与恢复合并成后台 isolate 的单次打开。（index-declarations-handwritten、migration-ladder-patch-stack、double-open-single-connection）

### G. 阅读器（reader）

- **G1 `ReadingPositionMachine`**：位置唯一所有者，含引擎丢失 / 加载失败事件。（reading-position-multi-owner）
- **G2 JS 引擎成为真源码**：移到 `assets/reader_engine/`，core 加三种 view mode 策略，接口齐全性在 headless 测试里对三种 mode 各断言一次；引擎注入合并成一次 evaluate。（js-shells-no-contract、reader-engine-js-as-strings）
- **G3 桥协议**：sealed `ReaderJsEvent` 单一声明，信封带文档 id 与代次，歌词 WebView 共用路由。（bridge-no-protocol）
- **G4 字符坐标**：Dart 侧 extension type 区分口径；映射表由 sanitizer 在产出章节 HTML 的同一次扫描里生成。（char-coordinate-systems）
- **G5 `OpenedEpubBook`**：打开、回退、路径解析一个对象，全部在后台 isolate。（epub-model-logic-in-page）
- **G6 拆 State**：G1～G5 落地后按子域拆 controller。（reader-state-god-object）

### H. 视频（video）

- **H1 `VideoProgressStore`**：唯一进度仓，策略按后端声明；旧偏好键在兼容窗口内单点双写。**拍**（video-progress-single-store）
- **H2 `VideoEpisodeSession`**：本集状态一个对象，换集即换会话。（episode-session-lifecycle）
- **H3 `SubtitleTrackRef`**：sealed 类型加 codec，对现存持久化值完全向后兼容。（subtitle-slot-typed-source）
- **H4 `SeekTracker`**：四套守卫归并成一个；mpv 独立事件队列先做 spike。（seek-landing-patch-stack）
- **H5 `VideoLibraryProjection`**：按 uid 增量 patch 的读缓存，后台维护不再挂在页面上。（video-library-projection）
- **H6 `PlaybackHoldSet`**：媒体无关，视频 / 音乐 / 有声书共用。（playback-hold-set）
- **H7 拆播放页**：`VideoPlaybackBackend` 接口每种后端一个实现。（video-page-god-state）

### I. 有声书、ASR 装配、音乐（audiobook-asr-audio）

- **I1 有声书单一身份**：两张表保留，新增稳定 `audiobook_id` 与绑定判别列，迁移回填。**拍**（audiobook-dual-entity）
- **I2 播放状态**：先把调轴写入改成单事务并收敛键前缀；迁专用表另拍。**拍**（audiobook-position-untyped-prefs）
- **I3 播放协调状态机**：先把现有判定与回归用例翻成表驱动测试再切换。（audiobook-controller-flag-state-machine）
- **I4 `ModelAssetManager`**：只管单飞、依赖顺序、进度、取消；就绪判据由各 provider 实现。（model-provisioning-duplicated）
- **I5 其余**：书架探盘移后台且只探一次；音乐刮削整次只建一份 scraper；远程音乐扫描跳过未变的 cue 与播放列表；`fushi-subtitles` 版本用根 `dependency_overrides` 加一条升级命令。（srt-listall-sync-stat-every-path、music-scrape-per-track-no-memo、remote-music-scan-refetch-cue-playlist、fushi-subtitles-sha-multi-pin）

### J. 词典与查词（dictionary-lookup）

- **J1 `LookupDocument`**：唯一规范模型，后台 isolate 构建一次，弹窗 JSON 与条目列表都从它投影；持久化字节不变。（lookup-document-multi-builders）
- **J2 `LookupQuery` 与本地管线**：app 与服务端共用一条管线；服务端查词移出 HTTP isolate。（remote-lookup-probe-interface-stack、dictionary-visibility-layered-filter）
- **J3 引擎装载**：`EngineLoadSpec` 派生值决定是否重装，纯显示设置不触发；装载移后台。（engine-reload-on-every-metadata-write、sync-tokenize-on-ui-isolate）
- **J4 弹窗桥与显示设置**：桥清单与显示设置描述表各一张，注入 JS、扩展编码都由它派生；现有 `--fushi-*` 键冻结。（popup-bridge-protocol-no-registry、popup-display-settings-handwritten-schema）

### K. 复习、制卡、Anki（srs-dart-mining-anki）

- **K1 `SrsCollection` 窄接口与类型化 op 目录**：取代 `noSuchMethod` 冒充，握手回报支持的 op 集合。（srs-remote-store-nosuchmethod-facade）
- **K2 `MiningDestination`**：sealed 三种目标加唯一解析函数；「开了转发到配对主机」的语义变化单独拍板。**拍**（mining-destination-as-anki-decorator）
- **K3 内核视图与变更流**：内核加牌组树 / 笔记类型视图命令；库自己发类型化变更流，删手动递增的修订号。（srs-dart-materialization-mirror、srs-manual-revision-signal）
- **K4 内核 op 目录**：内核事实在 Rust 维护并生成 Dart 枚举，宿主策略留 Dart。（kernel-op-catalog-duplicated-in-dart）
- **K5 `FushiFieldRole`**：字段角色单一枚举，别名表合一。（card-field-role-tables-scattered）

### L. 漫画与 OCR（manga-ocr）

- **L1 漫画进度单表**：章级表为唯一真相源，本地卷视为单章作品。**拍**（manga-progress-two-tables）
- **L2 OCR 引擎流水线**：整卷流水线与逐页缓存只写一份，引擎身份单一枚举。**拍**（ocr-engine-pipeline-per-engine-copy）
- **L3 ONNX 后端统一**：app 改用已有的 `dart:ffi` 后端，删带 19 个补丁的插件。（onnx-two-backends-plugin-patch-stack）
- **L4 其余**：页图不再整块过平台通道；PDF 栅格化移出 UI isolate；漫画 JS 桥类型化；NFKC 表合一；拆漫画页 State。（manga-page-bytes-through-plugin-channel、pdf-raster-dart-ui-app-only、manga-js-bridge-untyped、nfkc-multiple-partial-copies、manga-reader-god-state）

### M. 在线源与浏览（online-sources-browse）

- **M1 扩展管理一套**：Mihon 与 LNReader 共用仓库 / 目录 / 安装 / 更新。**拍**（online-host-twin-stacks）
- **M2 源偏好单一真相源**与 **LNReader 状态入库**。**拍**（source-prefs-dual-truth、lnreader-handrolled-persistence）
- **M3 其余**：目录取数与 Widget 分离供 ops 复用；sidecar 会话对象；合规门与平台门的组合门；浏览器外壳按粒度重建；扩展设置项单一描述表。（ops-reimplements-catalog、sidecar-session-state、online-gate-two-axes、web-browser-shell-rebuild、browser-ext-settings-handcopied）

### N. 下载与 BT（downloads-torrent）

- **N1 删旧 JSON 计划系统**。**拍**（dual-download-job-systems）
- **N2 resume 保留集合由登记派生**；**种子状态类型化**；**后端能力单层**。**拍**（resume-keepset-hand-union、stringly-torrent-state、backend-capability-double-layer）
- **N3 种子快照总线**：一处轮询、多处订阅。（poll-fanout-full-list）
- **N4 下载运行时装配进引擎**。**拍**（app-server-download-runtime-fork）
- **N5 拆管线**：特例收成按内容形态的策略；命名规则单一实现。（pipeline-god-object-special-branches、organize-naming-duplicated）

### O. UI 与设计系统（ui-design-system）

- **O1 删隐藏设计系统的死路径**。（dead-hidden-design-systems）
- **O2 皮肤分支收进组件**：功能页不再出现 `isGlassDesign`。（skin-branch-leaks-into-features）
- **O3 设置项只声明一次**：UI、ctl、设置搜索同源。**拍**（settings-body-escape-hatch-dual-declaration）
- **O4 快捷键分派计划**单表。**拍**（shortcut-dispatch-plan-scattered）
- **O5 原生表面焦点回收**统一机制；**动效时长** helper 合一。（native-surface-focus-reclaim-per-page、motion-gating-two-helpers）

### P. 工程基础设施与原生（i18n-tooling-tests-ci、native-rust-ffi）

- **P1 analyzer lint 取代文本守卫**：分批迁移，每批对应的守卫在 lint 生效后删除。（text-guards-instead-of-analyzer-lints）
- **P2 原生 crate 登记表**：接线、硬依赖判定、构建矩阵、ABI 校验都由它派生。（native-crate-registry 两条、build-script-matrix、native-source-key-triple-impl）
- **P3 FFI 核心**：共用 ffi 核心 crate（状态码、报错通道、缓冲区所有权、ABI 握手）、一个 Dart 加载器、常驻 worker；fsrs 类型化错误不再靠正则。**拍**（rust-ffi-core-crate、dart-native-loader-dup、ffi-async-per-call-isolate、fsrs-error-by-regex、ffi-marshalling-boilerplate）
- **P4 四端合成一个 cdylib**：等 P2、P3 之后评估。（single-native-cdylib）
- **P5 CI**：桌面构建 job 复用；工具链钉版单一来源；i18n 按域拆文件另拍。（desktop-workflow-fork、toolchain-pin-copies、i18n-monolith-merge-driver）

### Q. 统计、AI、排行榜服务与其余（stats-ai-leaderboard-misc）

- **Q1 自更新栈合一**。（update-stack-fork）
- **Q2 统计事实面常驻**：共享缓存加增量失效。（stat-facts-no-resident-state）
- **Q3 平台通道协议单一声明**。（platform-channel-no-contract）
- **Q4 其余**：诊断日志设施合一；app 与 Worker 线协议常量同源；Worker 路由表；AI 协议适配器。（diag-log-copy-paste、app-worker-wire-contract-dup、worker-route-table、ai-wire-protocol-switch-scatter）

## 3. 顺序

依赖决定顺序，不按域轮流做。

1. **第 0 批：现存 bug**。审计与核验顺带确认的 bug，按 bug 流程直接修，不等任何重构（§5）。
2. **第 1 批：登记表与地基**，后面几乎所有工作流都依赖它们，且都不改外部行为：F1 `PrefKey`、D1 `StorageArea`、A1 端点表与能力快照、C1 `OpSpec`、P2 crate 登记表、F6 `DatabaseSession`、P1 lint 基础设施。
3. **第 2 批：建在地基上的内核**：F2～F4、A2～A4、B1～B4、B6、C2、C5、D4、D5、E1、E2、E4、J1～J3、K1、K3、K4、G1～G3、H2、H4、H6。
4. **第 3 批：改持久化模型**（拍板后）：D2、D3、E3、F5、H1、I1、I2、L1、N1、B5。每项带迁移、旧版本兼容与备份格式策略。
5. **第 4 批：拆上帝对象**：F7、G6、H7、L4 的漫画页、N5、O2。前面的内核落地后才拆，否则只是把耦合换个文件。

每个工作流一个或多个 PR，各自带定向测试；不留双轨，迁一类删一类。

## 4. 需要拍板的事项

拍板台 id 前缀 `design-arch-`，2026-11-28 全部拍完：

| 事项 | 结果 |
|---|---|
| `batch-order` 按五批顺序开工 | 做 |
| `stored-path` 库里路径改「根 + 相对路径」（D2、D3） | 做 |
| `state-out-of-prefs` 进度等状态搬出偏好表（F5、H1、I2、L1） | 做 |
| `entity-merge` 有声书单一身份、删旧下载计划系统（I1、N1） | 做 |
| `cloud-tags` 云盘通道同步标签（B2） | 做 |
| `audiobook-kind` 有声书在媒体库里算什么（E6） | a：独立库种类 |
| `mining-forward` 制卡目标各处统一显示（K2） | 做 |
| `host-identity` 老配对条目补真实 hostId（B5） | 做 |
| `hidden-design-systems` 隐藏的 Cupertino / macOS 渲染器（O1） | a：整删 |
| `i18n-split` i18n 源文件按域拆分（P5） | 做 |

**只迁移一次**（用户在 `entity-merge` 下的留言：「我们不发版就只有一次迁移吧。其他的也是」）：改持久化的工作流在同一个发版周期内全部落地，期间不发正式版；schema 迁移合成一级台阶，旧数据兼容只考虑「上一个正式版 → 重构完成版」这一跳，不为中间形态写迁移。第 1、2 批不加 schema 台阶。

其余含用户可见变化、当时给不出具体取舍的工作流（M1、N4、O3、O4 等），开工前各自再上一条。

## 5. 状态

### 2026-12-12 续办

按拍板台 `design-arch-batch-order` 的 12 月 11 日复核记录，从 `develop` 的 `746b88c028` 分别处理余下五项。C4 在本轮确认保留离线命令、双语帮助、参数及退出码。P4 只评估，未切换生产链接方式。

「交付」列的 PR 在合入前都是草稿，合入、被驳回或改方案后回来改这张表；P4 只有 Windows x64 的数据，生产切换仍待拍板台决定（待登记，见 PR 说明）。

| 工作流 | 交付 | 验证及合流注意事项 |
|---|---|---|
| J4 弹窗宿主与显示设置 | [#5157](https://github.com/hajisensai/Fushi/pull/5157) | 48 项桥能力与 10 项显示设置。旧宿主缺省能力兼容。与弹窗相关的在途变更合流后，重新同步扩展镜像并验证。 |
| C4 共用命令框架 | [#5158](https://github.com/hajisensai/Fushi/pull/5158) | 三种传输与同一套命令分发。合入 #5155 的新命令时，批量冲突处理加入共享 SRS 表，模型动作按两端实际能力登记。 |
| C6 条件撤销 | [#5159](https://github.com/hajisensai/Fushi/pull/5159) | 存储后端核对写入凭据和字段。新 URL 条目只有仍未读取、未改动且能证明由本次创建才可移除，磁盘文件保留。与 #5155 合流时复核配置、书签、复习操作与回执范围。拍板 2026-12-14：① 升级前的操作记录（没有写入凭据）不保证可撤销——只会被拒绝（superseded / failed）或交后端按现状比较，逐操作结论钉在 `fushi/test/ops/goldens/op_undo_legacy_payload.json`，「这次什么都没改」只经 `OpUndo.affectedFields` 回空集声明（`opUndoFieldsWhen`），不在 restore 里凭载荷缺键回 done；② 移出成员把合集移空时凭据里记下整个合集，撤销在同一事务按原 id 重建（AI 与直连同一种行为）；合集域的操作只认已落库的合集 id（`persistedCollectionCtlId`），媒体服务器剧名分组的会话级负 id 在入口拒绝、不物化；③ 要撤销凭据的下载写操作落到没有条件撤销命令的旧互联 host 时在写入前拒绝（422 `undo_unsupported`，`DownloadUndoUnsupportedByHost`），要求经 `DownloadOpHost.facade(undoable:)` 显式传递。 |
| P5 工具链与发布构建复用 | [#5160](https://github.com/hajisensai/Fushi/pull/5160) | i18n 按域拆分已在 #5061 落地。复用构建保留发布入口和审批，合流时同时保留 #5155 的叠层 PR 触发规则。未执行真实签名发布。 |
| P4 四端动态库 | [评估与测量方法](2026-12-12-native-cdylib-evaluation.md) | Windows x64 实测单库小 22.30%，只载入计算模块时反而增加约 0.85 ms。建议保留分库，待其他平台、缓存和分发组成复核后再决定。 |

### 各批历史节点

| 项 | 状态 |
|---|---|
| 审计与核验 | 完成，原始结论在 `docs/reviews/2026-11-28-architecture-audit/` |
| 本方案 | 已拍板（§4） |
| 第 0 批 bug 修复 | 7 个已开 PR（#4615～#4621，BUG-5609～5615），2 条验证后不成立；遗留见 §6 |
| 第 0 批与第 1 批的前 12 条 | 已并入 `develop`（`9a147529a1`）：#4615～#4621、#4623～#4626、#4630，见 §10 |
| 第 1 批其余与拍板后续 | #4632、#4636 复审通过，在第二批合并里验证；#4631、#4628、#4637～#4640 第四轮返修中，见 §10 |
| i18n 拆分（P5） | 已按域拆分（#5061） |
| 第 2 批 | 已并入：C2 相关的 AI 作废 wire（#4664）、K1 / K3 / K4（#4671）、A3 / A4（#4681）、D4 / D5（#4674），见 §13；B1 / B4 / B6（#4672）、C2 + C5（#4668）、H2 / H4 / H6（#4676）、J1～J3（#4679）、F2～F4（#4680）第九轮返修中 |
| 第 3 批 | 已合入 develop（#4886，v183 单次迁移） |
| 第 4 批 | 三轮全部合入 develop：第一轮 #4892（§14），第二轮 #4930、第三轮 #4937（§15） |

## 6. 第 0 批的结论与遗留

| 线索 | 结论 |
|---|---|
| 存储页逐条删除会删掉手动封面 | 成立，BUG-5613，PR #4616。封面与着色器两个类目的明细改为只读（用户可见：这两类不再有逐条删除按钮，Anime4K 仍走专用按钮） |
| Texthooker 折叠开关切 Profile 后停在旧值 | 成立，BUG-5609，PR #4615 |
| 备份合并没有毒戳防护 | 成立，BUG-5612，PR #4620，同类 9 处一并修 |
| 同步维度吞掉取消与鉴权错误 | 成立，BUG-5614，PR #4621 |
| 有声书调轴写入不是原子的 | 成立，BUG-5610，PR #4617 |
| 音乐刮削架空 HTTP 缓存 | 成立，BUG-5611，PR #4619 |
| drift 与 drift_dev 钉版不一致 | 成立，BUG-5615，PR #4618 |
| 服务端 admin 订阅 id 未校验 `..` 与 `/` | **不成立**：id 只作数据库主键做参数化等值匹配，不进任何文件路径，没有穿越也没有注入。审计把它记成输入校验漏洞是错的 |
| 歌词 WebView 悬停查词漏释放背压 | **不成立**：歌词路径根本没有背压，不会卡死；连续悬停时请求会堆积，是性能差距 |

遗留，各归入对应工作流，不另打补丁：

- 封面按条目放开删除（自动截帧封面可删并同事务清引用）：归 D1 的条目级可删性。
- 三个宿主的订阅 id 校验与回包语义不一致（互联路由拒 `..` 而创建入口不拒；admin 的 enable 缺参等于静默停用）：归 C3。
- 歌词 WebView 共用正文的悬停背压实现：归 G3。
- 视频调轴的「值 + 戳」键对与有声书是同一机制，还没改用 BUG-5610 的原语：归 H1。
- 可移植设置合并、学习事实段合并的时间戳裸比较，在线同步侧同样没有毒戳防护，要两侧一起改：归 B7。
- 同步管理器书阶段内部的逐本 catch 没盘点是否吞取消与鉴权错误：归 B6。

## 7. 第 1 批第一轮结论

每条流在独立 worktree 实现、开 PR，再由独立审查读 diff。八条都没有发现现行外部行为变化；问题集中在「删了文本守卫但结构性接替不够」和生命周期细节。

| 流 | PR | 审查 | 要返修的要点 |
|---|---|---|---|
| F1 偏好键登记表 | #4630 | 要返修 | 派生名单只看固定键、通道判定用合并策略，两边可能不一致；`syncable` 字段没人读；进度类固定键不会被排除出设置类别 |
| D1 存储区域登记表 | #4624 | 要返修 | 所有者接口（条目枚举、条目级可删性、删除原语）没做，删除仍按条目种类分流；`documents_whitelist` 守卫删了没有接替 |
| A1 互联路由表 | #4623 | 通过 | 两条轻微：能力键成对求值的原子性、模块内路由遮蔽构造期不查 |
| C1 OpSpec | #4625 | 要返修 | 「带地址参数先确认」「装代码先确认」从默认拒绝退化成自愿标注；同意门是否真被读取没有结构保证 |
| P2 原生 crate 登记表 | #4626 | 要返修 | PR 路由与 CMake 重配不认登记表；`test_features` / `id_audit` 只对 fsrs 生效；三类被删守卫没有等价接替 |
| F6 DatabaseSession | #4631 | 要返修 | 懒建点先构造后登记，关闭期会留下没挂上的资源；`isDatabaseReady` 与封栈时机错位；还有缓存住旧连接的服务没登记 |
| P1 analyzer lint | #4628 | 要返修 | 插件装不上时诊断静默消失、没有兜底；`SegmentedButton` 子类化逃逸；纯度规则的传递闭包只查 Flutter |
| O1 删隐藏渲染器 | #4632 | 要返修 | 误删测生产 auto 路径的 macOS 集成测试；受影响测试没跑完；macOS 原生侧没验 |

各流迁不完的部分用「只减不增」的棘轮卡住，后续批次接着迁：F1 剩 453 个只登记名字的键、246 条未声明类型；P1 的 `path_provider` 直连 69 处、裸控件 20 处；其余见各 PR 正文。

实现时确认与审计不符的三处（以代码为准）：

- 凭据名单原来有两份且内容不一致（`PrefRedactionPolicy.sensitiveKeys` 与 `kCredentialPreferenceKeys`），登记表取并集。
- 功能模块开关是第三种策略组合：不随 Profile、任何备份类别都不出境，但 ctl 读值不打码。单一 scope 枚举表达不了，策略必须是正交字段。
- `analysis_server_plugin` 不能配 workspace 原来的 analyzer 13.3，版本不对时插件装不上且不报错；已升到 analyzer 14.7。

## 8. 第 1 批返修后的状态与遗留归属

第一轮返修（实现与复审都由独立代理做）之后：F1、D1、A1、C1、P2 复审通过；F6、P1、O1 还有未解决项，第二轮返修进行中。所有 PR 都没合并。

要拍板的 9 条已写进拍板台（`design-arch-b1-*`）：F6 关库期间的三处生命周期变化、凭据形状兜底误伤内容键、约 20 个子系统目录登记成存储区域、封面按条目删除与 Anime4K 收编、app 与服务端目录布局统一、控制通道 HTTP 急切校验、互联 host 判门收到路由表、fsrs / p2p / web_core 硬依赖、两处按平台选外观。

不需要拍板、归入后续工作流的遗留：

- F2：读写改成 `prefs.get(PrefKey)`，让字符串键写不出来。动态拼键的调用点现在在守卫扫描面外，只有这一步能根治；`kKnownPreferenceKeys` 剩 529 个只登记名字的键随之迁完。
- C2：`server.download.add` 的磁力参数「不带地址」的依据还在转发层的特例分支里，要收进参数类型；`page_backdrop` 这类枚举值来自 app 运行时枚举的操作，迁之前先定枚举放哪。
- P1：`fushi_platform_dirs_via_app_paths` 的作用域扩到其余自有包；lint 门与 `flutter analyze` 步骤合并成一次分析（有 10 个守卫按步骤名引用那一步，要一起改）。
- P2：`fushi/windows`、`fushi/linux` 的 `cmake_minimum_required` 抬到 3.19；golden-tests 与 ci-config-gate/guards 补齐主机测试库的 setup 步骤（现在记在只减不增清单里）。
- F6：`dispose` 基线里的进程级存量、`initialise` 里的全局装配闭包，归 F7（启动装配拆分）。

合并任务要照办的：

- #4616（BUG-5613）先合，#4624 后合并 rebase；#4616 新增的 `storage_usage_service_test` 用例要跟两处改名（`entry.kind == StorageEntryKind.readOnly` → `entry.wireKind == 'readOnly'`；`scanCategories(...)` → 测试辅助 `scanWith(...)`）。
- #4625 第一轮改过 `CLAUDE.md` 的操作目录规则那一行，与同批其它 PR 可能冲突。
- `fushi/test/sync/interconnect_video_fingerprint_test.dart` 的「同一文件本机制卡也在等」在 24-suite 批里红过一次（`stop()` 10 秒超时），换机和单独重跑都绿，没有分型到根因；读 PR CI 时留意，确认是负载下的既有不稳定就按 BUG 流程单独立项。
- #4631 的全量测试没在最终 HEAD 上整批跑过（约 450 个构造 AppModel 的测试），合并时的全量必须覆盖它。

## 9. 第 1 批待拍板项的结果（2026-11-28）

9 条 `design-arch-b1-*` 全部拍「做」。两个多选项：封面与 Anime4K 选 a（两件都做）；按平台选外观选 a（同意框和文本选择工具条都收成只按设计系统分）。维护者在控制通道那条下留言：服务端长任务补 `taskStatus` 没问题，两边同时更新。

| 拍板项 | 怎么落 |
|---|---|
| F6 关库期间的三处生命周期变化 | 已在 #4631 里，随它合并 |
| 凭据形状兜底误伤内容键 | 分支 `arch/pref-credential-shape`，叠在 #4630 上 |
| fsrs / p2p / web_core 硬依赖 | 分支 `arch/native-hard-deps`，叠在 #4626 上 |
| 控制通道进 handler 前校验完 | 分支 `arch/ctl-eager-validation`，叠在 #4625 上 |
| 互联 host 判门收到路由表（A2） | 分支 `arch/interconnect-gates`，叠在 #4623 上 |
| 约 20 个子系统目录登记成存储区域 | 分支 `arch/storage-support-areas`，叠在 #4624 上 |
| 封面按条目删除、Anime4K 收编 | 等 #4616 与 #4624 合并后做 |
| 两处按平台选外观都收掉 | 等 #4632 第二轮返修过审后叠在它上面做 |
| app 与服务端目录布局统一 | 归 D2，并入发版前那一次迁移（第 3 批） |

## 10. 第一批合并与第三轮返修的结论（2026-11-28）

**已并入 `develop`（`9a147529a1`）**：#4615、#4616、#4617、#4618、#4619、#4620、#4621、#4623、#4624、#4625、#4626、#4630。合并在本机集成分支上做，整体跑过目录枚举守卫、受影响测试与全量 analyze。合并时处理的三件事：

- #4616 与 #4624 在存储扫描 / 删除上的冲突取 #4624 的所有者模型；BUG-5613 的语义由「用户数据区域默认不可逐条删除」承担，`kDeletableEntryCategories` 已不存在，BUG-5613 文档的措辞待更新。
- #4617 的「不许手写注释剥离」守卫与 #4624 的两个存储守卫相撞。词法掩码原语拆成纯 Dart 的 `fushi/test/helpers/source_mask.dart`（`source_guard.dart` 整份转出它），`packages/*` 的纯 Dart 测试可以共用。
- `packages/fushi_engine` 的 `atomic_text_file_concurrent_test` 在整机多个 worktree 同时跑测试时红过一次（打开整机共用的 `%TEMP%ushi-atomic-write.lock` 被拒绝访问），单独跑是绿的。这是 develop 上既有的代码，已另开修复流 `fix/atomic-write-lock-contention`。

**第三轮复审结果**

| 流 | PR | 结果 |
|---|---|---|
| 凭据形状（BUG-5618） | #4636 | 通过，进第二批合并 |
| 删隐藏渲染器（O1） | #4632 | 第二轮已通过，进第二批合并 |
| DatabaseSession（F6） | #4631 | 复审通过，但与 develop 有冲突、PR CI 上有三处自己的红（纯 Dart 测试用了 flutter_test、手写注释剥离、一个靠调度顺序的用例在 Linux 上红），退回第四轮 |
| 原生库硬依赖 | #4639 | 未过：文档 / workflow 注释没扫清；Linux / macOS 上测试库带 raw_sql 的构建后核对被拿掉 |
| 控制通道急切校验 | #4637 | 未过：`server.scrape.sweep` 的任务终态不对应真实批次 |
| 互联判门（A2） | #4640 | 未过：字幕补全 / 图形字幕导出仍是两套机制；守卫的扫描清单是手抄的；旧配对设备丢了身份 |
| 子系统目录登记 | #4638 | 未过：守卫认不出「根 + 普通变量名」的派生；`screen_ocr`、`video_fingerprints.json` 等未登记；有一处靠改形参名过守卫 |
| analyzer lint（P1） | #4628 | 未过：浅取守卫的扫描面是目录白名单；「整行出现 clone 就放行」过宽 |

**返修中由集成方定下的口径**

- 旧配对设备（只有独立 token、没有设备 id 的行）必须仍被认作一台认得出的设备：凭证分「可单独识别的凭据」与「已配对设备信任级」两层。
- AI 识别跑完但没认出来算任务成功，失败只留给出错或被取消；同一动作同一对象只有一个在跑的任务。
- `web_adblock` 随数据根迁移一起搬；固定名字的临时文件进 `<临时根>/fushi_scratch`。
- CI 的 `web-core-linux`、`test-native-linux` 合并为 `host-test-libs`；`develop` 没有分支保护，不需要改仓库设置。

**新上拍板台的两项**：`design-arch-b1-native-no-fallback`（删 Dart 侧原生库加载失败的降级分支）、`design-arch-b1-task-rewatch-on-resume`（续接旧 AI 对话时重新盯未跑完的长任务）。

**遗留归属**

| 遗留 | 归属 |
|---|---|
| `local_audio_<时间戳>.db`、`window_icon_<预设>.png` 收进固定目录 | D2，并入发版前那一次迁移（第 3 批） |
| `epub_image_index` 的目录锁在 POSIX 上对同进程 isolate 不互斥 | 工作流 J（阅读器），第 2 批；现靠 unlink 语义与临时文件改名保证安全 |
| 取根函数返回类型的类型层封堵（约 250 个调用点） | 工作流 D，单独一条流 |
| `release.yml` / 桌面出包 job 的手写原生库构建换成登记表驱动的 action | 工作流 P，下一批 |
| 互联 handler 内二级路径分发（11 处子资源级可选能力、405 两种正文） | BUG-5298，工作流 A |
| 解析不出写死部分的动态偏好键 | F2（读写改成 `prefs.get(PrefKey)`） |
| PR CI 的 affected-tests 在改到枢纽文件时超 45 分钟预算 | 工作流 P |

## 11. 第二批合并与第 4–7 轮返修（2026-11-29）

**已并入 `develop`（`36b81e7e98`）**：#4632（删隐藏渲染器）、#4636（凭据形状）、#4631（DatabaseSession）、#4640（互联判门）、#4643（原子写锁竞争，BUG-5620）、#4652（套件级媒体路径探测只在组件测试里就地作答，BUG-5621）、#4639（原生库硬依赖）、#4637（控制通道急切校验）、#4647（续接旧 AI 对话时重新盯长任务）。合并时处理的事：

- `develop` 在此期间自己修过一次同一个红（`a1c10be2d3`，按「调用时是否处在 IOOverrides 里」判）。两个修法撞在 `fushi/test/flutter_test_config.dart`，取 #4652 的判据（只在组件测试的 FakeAsync 里就地作答，普通 `test()` 一律走生产的异步判存在）：它不依赖用例有没有装 IOOverrides，覆盖面是前者的超集。
- #4647 叠在 #4637 的旧头上，合 #4647 时再合一次 #4637 的最新头；`packages/fushi_server/test/admin_tasks_test.dart` 的冲突按「任务 id 断言取 #4647（带进程纪元），保留条数断言取 #4637」解。
- `docs/agent/repo-map.md` 里服务端任务终态那句跟着 #4637 最后一轮的口径改了（按结果对象判，规则只在 `admin_task_outcomes.dart` 写一次）。

**`develop` 尖端那次红的根因**：第一批里 #4618 把媒体路径探测的套件默认换成同步 `existsSync`（为了修组件测试里挂起的超时定时器），对整个套件生效，于是「互联 host 对网络盘零同步文件调用」的守卫（BUG-3756）抓到了测试默认自己塞进去的同步调用。不是 Linux 专属，是测试默认换掉了生产契约。#4652 把就地作答收窄到组件测试。`flatpak-baseapp` 那次红是上游下载超时，与改动无关。

**本机与 CI 的测试入口不一致**：`heavy.dart` 对纯 Dart 测试走 `dart test`，不加载 `fushi/test/flutter_test_config.dart`；CI 用 `flutter test`，会加载。套件级默认只在一边生效，这类红本机跑不出来。归工作流 P：两边统一成同一个入口。

**第 4–6 轮结果**

| 流 | PR | 结果 |
|---|---|---|
| DatabaseSession（F6） | #4631 | 第 4 轮通过（PR CI 三处自己的红与 `app_model.dart` 冲突已按根因修） |
| 互联判门（A2） | #4640 | 通过 |
| 原生库硬依赖 | #4639 | 第 6 轮通过（`native_libs.ps1` 不再用闭包跨函数传判据） |
| 控制通道急切校验 | #4637 | 代码通过；剩一句文档漂移由集成方在合并时改掉，「没配 TMDB 时查无被判成出错」另开一条流（见下） |
| 续接旧对话盯任务 | #4647 | 代码通过；唯一悬着的是停止口径，集成方定了（见下） |
| 子系统目录登记 | #4638 | 未过，第 7 轮返修中（上一轮代理写不了指定的 worktree，一行没改） |
| analyzer lint（P1） | #4628 | 未过，第 7 轮返修中（浅取守卫的命中面比触发面宽） |
| 删原生库降级分支 | #4648 | 返修中，含后来拍板的三处（复习库排程内核非空并删 wire 字段、服务端词典库加载失败即启动失败、Android 登记 AACS 库） |

**这几轮由集成方定下的口径**

- 停止 = 别再跑了：用户按停止时，排队中的那句话一并作废；被停掉的那一轮期间结束的长任务不再自动续一轮，结果留在队里，随用户下一句话或下一次任务通知交给模型。
- 自动续轮期间用户说的话，app 与互联 host 两边都排队。
- 没配置的可选资料源不算出错：已配置的源都答「查无」、其余只是没配置 → 结论是查无；`provider_unavailable` 只留给已配置的源请求失败，或一个源都没配。
- `fushi_lints` 退出 workspace 统一求解（它要的 analyzer 版本与 drift_dev 冲突），自带 `pubspec.lock`，入口统一经 `tool/pub_get_standalone.sh`。
- 浅取守卫不解析命令结构：扫描面里出现浅取参数的行逐行登记；自减表达式（`--depth == 0` 这类）按词法排除；守卫的触发面必须与扫描面一致。
- 互联 host 的几样服务按请求取数据库连接，不在服务启动时绑死某一代（归工作流 A，不在 #4631 里做）。

**第 7 轮新开的两条跟进**：`arch/scrape-notfound-vs-unconfigured`（上面第三条口径的实现，含「后来配上 key 时旧的查无条目要能重试」）、`arch/ai-send-outcome-consumers`（被作废的那句话还给输入框；ctl 与互联两个调用面只出方案、不动 wire）。

**Linux worker**：VM103（`fushi@192.168.1.42`）2026-11-29 起作为 `self-linux`（2 个槽位）进了本机的 dist 配置，参与负载均衡。接入时处理的两件事：Flutter 从 3.47.6 换到钉住的 3.50.0；prepare 用的国内镜像在这台机器上会把连接挂死（`flutter pub get` 停在一条不再收发的连接上），换成官方源。

**新增遗留**

| 遗留 | 归属 |
|---|---|
| dist worker 的 prepare 没有网络停滞上限：一条挂死的下载会让心跳一直续锁，这台机器的槽位对所有运行都显示占用 | 工作流 P（`fushi/tool/dist_test/worker_prepare.sh` 的联网步骤加停滞即失败） |
| 协调端被杀后远端的 prepare 不跟着退出，堆成孤儿进程 | 工作流 P，与上一条同一处 |
| 本机 `dart test` 与 CI `flutter test` 入口不一致 | 工作流 P |
| `Directory.systemTemp` 下约 25 处固定名目录改走登记的临时根 | 工作流 D，单独一条流 |
| 互联 host 服务在服务启动时绑死数据库连接（5 处工厂闭包） | 工作流 A |
| ctl 路由与互联 host 不回报「这句话被作废」 | 等 `arch/ai-send-outcome-consumers` 给出方案后上拍板台 |
| `tool/symindex` 不收非 workspace 包（`fushi_lints`） | 工作流 P |

**第三批（集成中）**：#4655（查无 vs 未配置）、#4638（子系统目录登记，第 9 轮通过：书库哨兵与导入残留登记为「不随数据根迁移」，迁移白名单从登记表派生、与登记前逐项相同）、#4656（被作废的话还给输入框，状态归控制器）。#4628 第 7 轮通过，与新 `develop` 有三处冲突，合并后再进。新上拍板台：`design-arch-b1-ai-ask-outcome-wire`（命令行与互联远端界面得知「这句话被作废」，要在两个协议面各加一个字段）。#4656 的遗留：连接外部 MCP 的准备期间按停止不立即生效（不丢字），要改引擎的发送时序，单开一条流。

## 12. 第三、四批合并与第 10–11 轮返修（2026-11-29）

**第三批**（`develop` = `0e2335455b`）：#4628（analyzer lint，P1）、#4655（查无与未配置分开）、#4638（子系统目录登记）、#4656（被作废的那句话还给输入框）。

**第四批**（`develop` = `d02b183df0`）：#4648（删原生库降级分支，含复习库排程内核非空、Android 登记 AACS 库）、#4660（准备期间按停止当场作废）、#4661（dist prepare 联网步骤停滞即失败、协调端被杀后远端跟着退出）、#4658（fushidicts 做成主机测试库，服务端词典库加载失败即启动失败）、#4657（进程内任务表统一成 `ProcessLocalTable`）。

合并时处理的事：

- 第三批四条互相之间的交叉红：纯 Dart 测试用了 `flutter_test`、`whileOpen` 守卫抓到新加的取目录调用、一个已删掉的形参还在被传、lint 账本有 41 条登记数多于现状（按 analyze 的输出逐条调低或删掉）。
- 第四批：`packages/fushi_server/test/admin_tasks_test.dart` 还在传已删掉的 `p2pAvailable`；`docs/specs/2026-10-26-ai-operations-agent-design.md` 同一行被 #4657 与 #4660 各改了一处，两处都保留。
- #4648 把「没有 fushidicts 动态库就整组 skip」改成硬要求后，本机没有这份库的工作树会红；#4658 正是补这份主机测试库的，所以两条并在同一批里合。

**这两批由集成方定下的口径**

- 进程内 id 的定义库是登记制：`packages/fushi_cli/lib/src/process_local_id.dart` 的顶层声明与成员清单由守卫逐条对账，新增任何声明都要改登记。Dart 的私有按库算，同库的子类 / 别名 / 扩展都够得着私有构造器，语言层堵不住，只能由守卫守。
- 会话类进程内表保持安全随机 id，不并进 `ProcessLocalTable`；视频页等任务表改成「已结束的最多留 20 个、结束时清」；联网搜索结果 id 变成 `r-<纪元>-<序号>`。
- 词典任务 id 由整数改成字符串。
- `sched` 这个 wire 字段在 wire 格式升版前保持常量 `true`。
- 无降级守卫按身份登记，上限 5 条：3 条「加载失败的终点」、2 条跨 isolate 错误信封，只减不增。

**Linux worker 的现状（改写 §11 那一段）**：VM103 只有 3.4 GB 内存、没有 swap，编译会被系统杀掉并留下挂着锁的孤儿进程。它已从默认池 `workers.local.json` 里拿掉，只留在 `workers.linux-only.json`（1 个槽位），要只打 Linux 时显式用这份配置。内存加到 8 GB 以上之前不放回默认池。

**本机验证的两个现象**（都不是代码结论）

- `pre_push_check` 里三个 analyze 并行会撞 12 GB 的内存上限，`flutter analyze` 以 `-1073740791` 退出；单独重跑是 0 问题。
- 引擎包测试有一次卡在某个套件的加载阶段 30 分钟不动，被 heavy 结束；该套件单独跑是绿的，重跑整包也绿。

**新增遗留**

| 遗留 | 归属 |
|---|---|
| `pre_push_check` 的三个 analyze 并行超出内存上限 | 工作流 P（串行，或按内存预算排） |
| `dist_test` 把被 `@TestOn` 过滤掉的套件算成红（`flatpak_launcher_x11_fallback_test.dart` 在 win / mac worker 上零执行） | 工作流 P |
| `tool/dart_format.sh` 不自检独立求解的包有没有解析 | 工作流 P |
| dist 批量命令里带 runId 的锁契约；wight-* 两台机器要重跑一次 `worker_setup` | 工作流 P，后者要通知机器主人 |
| 本机 `C:\Windows\System32\taskkill` 有一个零字节的同名文件，会挡住不带扩展名的调用，删它要管理员权限 | 等用户处理 |
| 命令行与互联远端界面不知道「这句话被作废」 | 拍板台 `design-arch-b1-ai-ask-outcome-wire`，等拍板 |

## 13. 第五至十三批合并（2026-11-29 ～ 12-01）

| 批 | `develop` 尖端 | 并入 |
|---|---|---|
| 5～7 | — | #4664（AI 提问带 id，命令行与互联远端得知「这句话被作废」，关拍板台 `design-arch-b1-ai-ask-outcome-wire`）、#4673（本机 pre-push 对齐 CI 快门） |
| 8 | — | #4671（K1 / K3 / K4：`SrsCollection` 窄接口、类型化操作目录、内核命令目录生成 Dart 枚举） |
| 9 | — | #4687（develop 发布红：BUG-5626～5628）、#4681（A3 / A4：互联 host 不可变装配 + `InterconnectHostRuntime`） |
| 11 | — | #4692（本机加载 prebuilt 原生库前按戳记核对源码键） |
| 12 | `0785cceba3` | #4674（D4 占用快照、D5 专属临时根）、#4695（常驻辅助 isolate 随所有者退出，`spawnOwnedIsolate`）、#4696 / #4698（补丁包改内容寻址副本 + path override，全局 pub cache 不再被改写） |
| 13 | `9c145e3c3e` | #4694（算力调度器重写：每机一个常驻调度器，heavy / dist_test / pre_push 是它的客户端）、#4707（Windows 原子写改 POSIX 语义替换，BUG-5651） |

合并时处理的事（集成方提交）：

- 第 12 批：fushi_music / fushi_rwkv 挂上 fushi_lints 并纳入专属临时根规则；Anki 媒体暂存写入按目标内容落位（同内容不替换、同目标本 isolate 串行、跨进程改名失败核对目标内容）；pre-push 在包测试前照 workflow 取 RWKV 权重；AVIF 预取帧测试改等组件观察点，「按轮数封顶等真异步」收进棘轮守卫（存量 40 处）；单独分析的包从 `gate.dart --list-mounts` 派生。#4695 审查遗留登记 BUG-5649（drift 后台 isolate 未关库泄漏）。
- 第 13 批：`heavy.dart` 冲突按两边意图合并——develop 的 patched pub 链接与 i18n 生成合成 `_localTreeReady`，外包测试与本机执行两条路径都先过它，准备失败一律 127（不透传子进程码，1 会被读成测试红）；调度器只经 `suite_load_stall` 引用 `pre_push_selection.descendantPids`，develop 对该文件的改动不涉及守护进程行为，只更新 behaviourHash，代数仍 11。#4707 在集成 pre-push 上被 `host_native_libs_entry_guard`、`source_guard_adoption`、Lens 接线守卫抓到三处，在原 PR 修完再合。

**本机验证的现象**（不是代码结论）：第 13 批最后一轮全量 pre-push 在机器过载时（fushi_engine 包测试 2729 s，平时约 350 s）SRS 测试成片 30 s 超时并连带「store 已关闭」，fushi_server 撞上另一个 serve 进程占着数据锁；两包完整测试单独重跑全绿（4337 / 836 个），按伪红处理。

**新增遗留**

| 遗留 | 归属 |
|---|---|
| drift 后台 isolate 未关库泄漏 | BUG-5649 |
| 只改 lib、不改 Windows 专属测试文件的 PR 不开 windows job；逐用例 `testOn: 'windows'` 的用例在 CI 上零执行；FAT / exFAT / 网络盘上退回 `File.rename` 未实测 | BUG-5651 遗留 |
| 第 13 批 fushi_server 过载那轮出现的另一个 serve 进程来源 | 未查到，重跑未复现 |

## 14. 第 4 批第一轮（2026-12-04 ～ 12-05）

流程收紧：每条流一次复审、至多一次返修，不再复审（用户 2026-12-04 嫌额度与速度）。

| 流 | PR | 结果 | 剩余（第二轮） |
|---|---|---|---|
| F7 AppModel | #4883 → batch4 `d93e341e0a` | 抽出五个域服务的 Provider，直取存量（292 文件 / 2437 处）用 `app_model_domain_access_baseline.tsv` 棘轮冻住 | 方案表其余 12 个服务；直取存量随 F3 清零；BUG-5848 |
| G6 阅读器 State | #4877（base=develop） | 拆出 `ReaderStudyClockController`、`ReaderChapterContentCache`；G1～G5 只在 develop，故直接合 develop | 其余 9 块（cue 集、有声书绑定、歌词、视口、翻页、选区、制卡、开书会话、面板）；阅读计时与 `StudyClockRunGate` 两套判据合一属行为口径，另议 |
| H7 视频页 | #4878 → batch4 `e5f91f7ada` | `VideoPlaybackBackend` 每后端一实现（第一步） | 第二步 BUG-5839：字幕存取策略、网页档控制器、其余 172 处分支；依赖只在 develop 的 H3 |
| L4 漫画页 State | #4879 → batch4 `3d74b234b8` | 拆出分镜导航、学习会话、进度记录 | OCR、查词制卡、输入、换章装载、全屏 chrome + 静态纯函数 5 块 |
| N5 下载管线 | #4876 → batch4 `edb90fcf4e` | 按内容形态的特例分支收进策略对象，命名单一实现 | sealed `ReleasePayload` 落库 + 按阶段拆处理器 + 定向查询索引：要加列，并进第 3 批那次迁移（发版前只一次） |
| O2 皮肤分支 | #4875 → batch4 `3b20e51c85` | 一部分收进组件，`skin_branch_leak_ratchet` 棘轮 | 功能页约 181 文件 / 457 处按目录逐页收；阅读器 / 视频 / 漫画三页 147 处等对应拆分完成；`theme_notifier.dart` 34 处要先把判据源头挪进 `utils/adaptive` |

**基线问题**：`integration/batch3` / `batch4` 起点比 develop 落后约 1230 个提交，G1～G5、H3 只在 develop 上。第二轮不在旧基线上继续：第 3 批、第 4 批先各自合 develop 一次后开整批 PR 合入，第二轮从新的 develop 另开集成分支。

## 15. 第 4 批第二、三轮（2026-12-05 ～ 12-06）

第二轮在 `integration/batch5` 做（#4893–#4920，25 步），整批 #4930 合入 develop（`798ddb3110`）；第三轮在 `integration/batch6` 做（#4921–#4936），整批 #4937 合入 develop（`d947dd0db3`）。每步一次复审、至多一次返修，复审通过由复审方直接合进集成分支。

| 对象 | 结果 |
|---|---|
| F7 AppModel | 拆完：12 个服务各有 Provider，`SyncHostAssembly` 只依赖 `SyncHostContext`，`PopupDictionaryEntry` 独立；设置上下文的 AppModel 只从 `ref` 派生（同类的阅读器 / 视频快捷设置面板双来源一并删掉） |
| G6 阅读器 State | 9 块全部拆出，State 只留组装与 build |
| L4 漫画页 State | 拆完，只剩几个一两行的组装方法 |
| H7 视频页 | 播放 driver 按本地 / 远端流 / 流式原盘拆成三份，远端字幕收成 `VideoSubtitleSourceProvider`，BUG-5839 结案；字幕选择编码唯一实现在零依赖包 `packages/fushi_subtitle_ref`（原定 fushi_core，因 `dart compile exe` 构建钩子限制改包） |
| N5 管线 | sealed `ReleasePayload`、按阶段登记表、按 fingerprint / torrentHash / targetSourceId 索引查询、元数据身份表达式索引（BUG-5873），持久化变化在 **v184** 迁移 |
| O2 皮肤分支 | 功能页清零、守卫零容忍；样式契约统一为 `FushiSkinStyle` / `fushiStyleBySkin`；BUG-5866 / 5867 / 5868 / 5871 / 5875 结案 |
| 遗留 BUG | 5854（错误映射单一来源，CLI / 服务端错误码随 engine）、5855、5841 / 5849 / 5853 / 5857、5864（删除时文件被占用回 200 + `deletedFiles: false`）、5869 / 5870、5872 已修 |

**全量验证**：本机全量 analyze 的 lib / test 分片仍会崩（0xC0000409），两批都按分片在 self-linux 拿齐 No issues；根因修复 #4936（BUG-5877）合入 develop 后生效，待下次全量确认。全量 dist：第二轮 6526 suite / 60277 测试、第三轮 6530 suite / 60287 测试，真红全部按根因修完。29 个 macOS 专属 suite（含 BUG-5863）无节点可跑，看 develop CI。

**仍在账上**：
- BUG-5876：源码守卫按字面量切片的机制已建（语法树定位工具 + 棘轮），基线还剩 65 个文件 / 145 处，随改动逐步清。
- 拍板台待用户拍：`design-reader-panel-kit-merge`（两份阅读器面板 kit 以哪份为准，BUG-5874）、`design-video-episode-token-padding`（集记号统一 S01E02）。
- `fushi_skin.dart` 2 处 `Icons.radio_button_*` 要清零需重新子集化 FushiIcons 字体。
