# RWKV 排程加入卡片内容与查词信号

所有者 2026-12-11 拍板。目标：让复习调度模型多看到 srs-benchmark 没有的两类信息——卡片上的词本身（主要帮新卡与前几次复习），
以及复习之外的查词（阅读器 / 视频 / galgame / 全局查词）。复习评分仍是唯一训练标签；新信号只有让**样本外** log loss 真降才启用。

## 拍板结论

1. **模型**：现在下发的 kuma3 / JSchoreels 权重只是暂用（分发许可未决，见 `native/fushi_rwkv/UPSTREAM.md`「小模型权重的许可」）；
   正式训练基于之后换用的 MIT 模型。注意：若混训 srs-benchmark（anki-revlogs-10k），那份数据自身的条款仍约束训练出的权重能否分发，
   混训前核对；不能分发就只把它当对照集。
2. **词与查词数据默认包含**：用户加入复习历史捐赠时，词与查词数据默认一起上传（捐赠页可关掉这一项）。
3. **词与查词数据不共享给 anki-rwkv**：复习记录（`.revlog` + 附加文件）照旧进 anki-rwkv 的 feed；词与查词数据只 Fushi 自用，
   不进 feed，不给 anki-rwkv、OSR 或任何第三方，不公开。
4. **训练不急**：先攒数据，数据量够了再训练。现在只做第 1 步（本机记录）与第 2 步（上传）。截至 2026-12-11 捐赠者 62 人、复习 244 万条。
5. 下文各步的设计约束一并拍板。

## 第 1 步：本机记录查词事件（先做）

现有查词历史（`fushi/lib/src/models/dictionary_repository.dart` `addHistoryResult`）去重、有条数上限、无时间戳，不能用于训练。

- **存储**：Rust `native/fushi_fsrs` 的 store 里新建查词事件，按 **sync2 追加式操作**设计（唯一 id、HLC 时间戳、只增不改）。
  理由：查词将来参与排程，不同步就会让各设备排出不同的到期（与 BUG-5488 同类）。先只写本机也可以，但格式一次定成可同步的。
- **每条字段**：
  - 词键：**固定用 JMdict 词条**的「词头 + 读音」（不依赖本机装了哪些词典）；查不到 JMdict 的记本机词典还原结果并标记来源。
  - 同形多词条：记候选里用户实际展开 / 制卡的那一条，其余作为候选列表。
  - 时间戳（ms）。
  - 来源类型：`reader` / `video` / `galgame` / `global` / `srs_review`（复习页里的查词也要记，训练时按下面的泄漏规则处理）。
  - 弹窗停留毫秒数（记原值，训练时截断上限）。
  - 是否这次直接制卡（制卡时把卡 id 关联到这条事件）。
- 存原始数据；误点阈值（停留过短、短时连查）留给训练时调。
- 这一步不上传、不依赖后续方案。

## 第 2 步：随捐赠上传（复用现有捐赠）

复用 `docs/specs/2026-11-26-srs-review-donation.md` 的 donorId / donorKey / 撤回 / R2 捐赠配额池，不另建一套。

- **新对象**：`srs-donations/<donorId>.content.age`（age 密文），与 `.revlog` 同生同删（撤回一并删；用户关掉「词与查词数据」时单独立即删）；**不出现在 anki-rwkv feed**（feed 只列 `.revlog` / 附加文件）。
- **加密**：设备端用内置的 Fushi 公钥做后量子公钥封装加密（age 原生 ML-KEM-768 + X25519 混合收件人，所有者 2026-12-11 拍板），Worker 与 R2 只见密文；私钥不在任何服务端。
- **内容**（卡片 / 笔记 / 牌组 id 与 `.revlog` 用同一套本机随机映射，才能对齐；时间用相对天数 + 当日内偏移）：
  - 卡片的词：**全部上传原文**（词头 + 读音），不设白名单（所有者 2026-12-11 拍板）。只用**黑名单**排除：
    ① 用户在捐赠页排除的牌组 / 卡片——这些卡上的词也不随查词出去（关联到它们、或词键相同的查词只留时刻 / 来源 / 停留）；② 格式确定的私密信息（邮箱、URL、带分隔符的电话号码），这类只传属性（字数、文字种类）。
    不做「像随机串」之类的启发式判断（误判两头都有，判不准）。
    卡片其它字段（例句、笔记）一律不碰。取不到词的卡（句子卡等）只传属性或留空。
  - 查词：**全部上传**（所有者 2026-12-11 拍板），含对不上任何卡的查词；每条保留完整相对时间（相对天数 + 当日内毫秒）、
    来源类型、停留、是否制卡、关联卡（有的话），不打乱顺序——误点过滤（停留过短、短时连查）要靠当天内的先后与间隔。
    不传书名、视频名、游戏名。用途：对得上卡的进复习行特征；对不上卡的用于跨用户的「词被查频率」难度先验与用户水平估计。
    已知风险：查词序列可能还原出用户读的书 / 玩的游戏，靠设备端加密、只 Fushi 自用与训练隔离控制。
- **同意文案**：捐赠页加一行说明词与查词数据、默认勾选、可关（关掉立即删服务器上的这份）；写明它只 Fushi 自用、不给 anki-rwkv。写明撤回删掉服务器上的数据，
  但已经训练进下发权重的部分无法移除。
- **已有捐赠者**：他们按旧文案同意的（不含词），首次升级后提示一次，确认前不传新对象。

## 第 3 步：模型输入与训练（数据够了再做）

- **先做离线试验**再改结构：冻结现有模型，用小残差模型（GBDT / logistic）只拿词属性与查词汇总特征拟合前 1～3 次复习的残差。没有信号就不改 RWKV。
- **查词作汇总特征**挂在复习行上，不作为独立序列行：「上次复习以来查词次数」「最近一次查词距今」「建卡前查词次数」「来源分布」。
  回放长度不变（查词量可能是复习的数倍，冷启动 / 内存问题见 BUG-5525、BUG-4012），也不必逐个排除「当天复习数」类簿记。
- **泄漏规则**：制卡那一刻的查词不算；`srs_review` 来源只有时间戳严格晚于该卡这次作答的才进入特征（出题面查词就是「不会」的信号）。
- **词表示**：属性（词频档、字数、汉字学年；词频由训练端按词头查公开词频表得到，不上传）+ 跨用户的词被查频率+ 字符级小编码器先上；`hash(词头 + 读音) mod N` 分桶嵌入等用户数足够再试（用户少时它只会记住训练用户）。
  卡片内容静态，嵌入按卡缓存，只算一次。
- **混训**：srs-benchmark 样本内容 / 查词通道填 0，加「无内容」「无查词」两个标记位（条款见拍板结论 1）。
- **推理端**：`native/fushi_rwkv` 的小模型推理按层数组合手写，加编码器 / 嵌入要新权重格式、黄金向量对拍、int8 路径、五端构建与跨平台一致性测试，单独一步做。
- **训练数据隔离**：训练在**单独的 Windows 账户或单独 PVE 虚拟机**里跑，解密私钥只在那边的 DPAPI 下。与 AI 代理同账户的 DPAPI 挡不住代理（它能直接 `CryptUnprotectData` 或改脚本打印张量）。
  训练脚本内存中解密、直接转张量，不落明文、日志不打印原始数据。

## 第 4 步：验证与上线

- 按用户整体留出一部分 Fushi 用户作测试集，置信区间按用户 bootstrap。
- 按「第几次复习」分组看 log loss。
- 基线是「同一份 Fushi 数据微调、内容与查词通道全填 0」的模型，不是现在下发的权重（否则把适应 Fushi 分布的收益算到新信号头上）；
  在它之上分别去掉内容、分桶嵌入、查词做消融。srs-benchmark 测试集不得变差。
- 新权重带版本号下发，旧权重保留作回退。

## 现状与上线顺序（2026-12-14）

- **已做**：第 1 步（本机记录查词事件）、第 2 步（随捐赠上传内容文件：导出、设备端后量子 age 加密、上传 / 单独删除 / 补传、管理端拉取），
  训练端的内存解密加载、特征、基线与训练循环骨架（`tool/rwkv_train`，Python 单元测试由 `rwkv-train.yml` 的 `rwkv-train` job 守）。
- **延后（拍板：数据够了再做）**：第 3 步的训练与模型评估、第 4 步的验证与上线。`tool/rwkv_train` 的训练循环是骨架，不是可下发模型的流程；
  `native/fushi_rwkv` 推理端不动、不下发任何新权重。**清理 / 开工条件**：捐赠里带内容文件的 Fushi 用户达到能按用户留出测试集的规模
  （所有者按「捐赠者到 30 人提醒」的 kaguya bot 通知判断）时，按第 3、4 步开工；在那之前不把训练结果接进 app。
- **上线顺序（必须照做）**：app 在 `develop` 每次 push 都出 debug / TestFlight 包，而内容上传随收件人常量默认可用。所以合入 `develop` 之前，
  先在线上 leaderboard 依次：① `wrangler d1 migrations apply`（0035 内容列、0036 侧文件对象名与撤回代号）；② 部署新 Worker
  （`PUT/DELETE …/content`、管理端内容清单）。顺序反了，客户端的内容上传会 404 / 400 进入待补传，旧 Worker 也不认撤回代号。
- **还没有端到端验证**：真实设备查词 → 落库 → 捐赠导出 → age 加密 → 上传 → `srs_content_pull` 拉取 → 训练端解密，至今没有跑过一次真实捐赠上传；
  上线前要在部署好的 Worker 上走一遍并留证据。

## 实现契约（2026-12-11 开工）

各块并行实现，接口以此为准；实现中发现必须改的，改这里并在回报里写明。

### 查没查当复习信号：两个难点怎么处理（2026-12-24）

「查了 / 没查」是带噪声的观测，不是评分：复习评分仍是主标签，查词只作特征与辅助目标（看到时会不会查）。

- **一词多义**：不硬分义项（各词典义项对不上，还会切碎数据）。记忆单位仍是词头 + 读音，记下查词出自的**原句**，以后用原句与卡片例句的
  相似度作软权重（相似度本身还没做，等第 3 步）。
- **原句只在本机**：存附表 `lookup_ctx`，不是操作——不同步、不进备份（备份导出的是操作流）、不进捐赠；`lookup_read` 要显式
  `context: true` 才给，捐赠导出不要它。清除查词（本机或别的设备发起）时由 `erased` 上的触发器一起删，删 profile 一起删，
  安全重建切换 / 退回时跟着查词搬。
- **等了多久**：`shownMs` = 文字出现到查词的毫秒数。视频 = 这条字幕上屏起（含暂停）；texthooker = 这一行收到起；小说 = 停在当前位置起
  （一页多句，含读到这句之前的时间）；其余表面不知道，留空。它与停留 `dwellMs`（弹窗开着多久）是两回事。
- **拆词出错**：查了的词是用户自己点的；没查的词才靠自动切词。所以「看到没查」由原句读时推导、不落库
  （`packages/fushi_engine/lib/srs/srs_lookup_exposures.dart`，规则见类注释），并用用户实际点的位置量切词的一致率。
  `fushi srs lookup-exposures [天数]` 看结果（不回原句）。不引入形态素分词器，用现有词典最长匹配。
- **没查的词不随捐赠上传**：它是正文的词序列，超出现有捐赠同意的范围；要用它训练得先另行拍板。
- **词键**：没装 JMdict 系词典的用户记的全是 `local`。规范化放在训练端（`fushi_rwkv_train/jmdict.py`，表由 `build_jmdict_table.py` 从
  JMdict 生成，作业配置 `jmdict_table`）：词头 + 读音只对应一个词条时归到该词条，同音词分不清就不归。app 不用多带词典，已记的历史也适用。

### A. 查词事件存储（Rust `native/fushi_fsrs`）

> 2026-12-11 实现时按代码现状改写（原文写的「sync2 操作体 / `srs_lookup_events` / UUIDTEXT」是协议 3 的说法，现行同步是协议 4 新代存储）。

- **操作**：协议 4 的种类 16 `Lookup`（`native/fushi_fsrs/src/gen4/op.rs` `Lookup4`，只增不改，op 键 = 设备 + seq 自带先后，无单独 HLC 字段）。
  不认识种类 16 的旧版本按现有未知种类规则原样存、原样转发、不投影，**不抬 `minReader`**（仍是 4）；新版本开这样的库时缓存层就地升级
  `LookupFill`（`CACHE_RULES` 10，`store/gen4/cache.rs`）把真相里的查词补进投影。承袭日志（heritage）拒绝种类 16。
- **线格式**：`id` 键 | 掩码 | `at` | 词头 | 读音 | `key_src` 码 | `source` 码 | [`dwell_ms`] | [`card`] | [候选 n + (词头, 读音)×n]；
  码表冻结只加不改：`key_src` = `jmdict` / `local`，`source` = `reader` / `video` / `galgame` / `global` / `srs_review` / `other`；
  将来的新值写成 255 + 文本（老版本读成原文，Dart 读成 `other` / `local`）。默认值（停留 0、无卡、无候选）不写；候选最多 256 个。
- **投影**：派生表 `lookup_ix`（按集合 `col`，主键 `(col, at, id, k)`，索引 `lookup_id (col, id)`、`lookup_word (col, hw, rd, at, id)`、`lookup_card (col, card)`），
  schema `40029` 建 `lookup_ix` 与前两个索引；`lookup_card`（查词彻底清除按卡找关联）在 `40030` 加（从 40027 / 40028 / 40029 都只加对象、就地升级）。
- **本机附表**：`40033` 加 `lookup_ctx (col, id, sentence, off, shown)`（见上一节）；`event.context = {sentence, offset?, shownMs?}` 与查词同一事务写入，原句最多 8192 字节。
- **命令**（`store/gen4/cmd/lookups.rs`，经 `ffsrs_store_sync2` 分派，登记在 `op_catalog.rs`）：
  - `lookup_record {event}`：改投影的本机写（进写锁、回包带本机状态行、同步发出去）；同一个事件 ID 在集合里只记一次（回 `recorded: false`）；
    卡 ID 落库时归一。只读副本（查词弹窗辅助进程）上被拒，记录要交给主进程。
  - `lookup_read {from?, to?, headword?, reading?, after?, limit?, context?}`：读快照、不进写锁；按 `(at, 事件 ID)` 升序（各设备同序），
    `limit` 默认 1000、上限 10000，回包 `{events, next}`，`next` 是不透明游标，原样放进下一页的 `after`，null = 读完。卡 ID 按读的这一刻归一。
- **清除**（拍板 `design-lookup-purge`）沿用 `purge` 本机写命令。`kind=lookup` 要显式选择范围，`scope=word` 按词头精确匹配，候选命中也清整条；
  `scope=window` 按毫秒半开区间 [from, to) 清，UI 按本地自然日含首尾两天；`scope=all` 清当前复习库全部。入口在「同步与历史」。
  清卡和清笔记时在同一写事务里查出关联卡（含已知别名）并连带清查词。只清当前库已收到的记录，其他设备还没同步过来的记录、此后新查的词、备份及既有捐赠不在范围内。
- **操作与证明**。`purge_targets_v1` 仍按原规则参与作者签名。`purge_targets_v2` 从已签名的种类 16 信封直接取操作号（作者、序号），
  所以原段和转发剔除槽都能验证，不改任何旧签名。新增原生种类 17 `LookupPurge`（fmt 5），载荷为数量及严格升序的 1 到 1024 个操作号，
  不带查询文本或卡 ID。目标必须是清除者已经见过的查词操作。旧读者按未知种类保存和转发，实际执行与重切件校验需新读者。
  受信前与常规清除一起扣住。执行后原操作落成空洞，同时清理投影、转发副本、数据库和 WAL 残留。语义摘要按查词事件 ID 与活动操作号计入，
  版本向量标签升为 `7:`。删 profile 时随集合删除。
- **Dart 绑定**（`packages/fushi_engine/lib/srs/srs_lookup_events.dart` 值类型，`SrsDbStore` 上的方法；远程 `SrsCollection` 不需要）：
  `Future<bool> recordLookup(SrsLookupEvent)`、`Future<List<SrsLookupEvent>> lookupEventsBetween({int? fromMs, int? toMs})`、
  `Future<List<SrsLookupEvent>> lookupEventsForWord(String headword, {String? reading, int? fromMs, int? toMs})`、
  `Stream<SrsLookupEvent> lookupEventsAll({int pageSize = 2000})`。

### B. 查词入口接线（`fushi/lib`）
- 单一入口 `LookupEventRecorder`（打开 → 关闭 / 制卡 → 写一条）；所有弹窗查词点（阅读器、视频、galgame、全局 / 词典页、复习页、互联 host 代查）都经它，
  守卫测试钉住「新的查词点没接 recorder 就红」。词键按 JMdict 规范化（有 JMdict 用它，否则本机词典结果，`key_src=local`）。
- **实现（2026-12-11）**：`fushi/lib/src/srs/lookup_event_recorder.dart`（纯 Dart）。
  - 表面不自己拼事件，只报「此刻在屏的查词页」给 `LookupEventSessionSet<K>.sync`：新键 = 打开，消失的键 = 关闭（写事件），
    同键换结果 = 加载更多（同一次查词，候选按最新结果算）。没有词条的结果不记。
  - 停留 = 单调时钟差（原值）；时刻 = 打开时墙钟。制卡关联只认这一页收下的第一张卡：同步落卡用回包句柄，后台写入等
    `MineOutcome.queued(landed:)` / `MinePopupResult.queued(landed:)` 落地拿句柄；句柄→卡 UUID 由写入端在复习库里换
    （`recordLookupInStore`，笔记的第一张卡，按 `clozeOrd`、卡 id），卡落进 Anki 时换不出、关联为空。
  - 词键：制卡的词条，否则排第一的词条；结果里有同词头、读音相同（平片假名不计）或本机词条没写读音的 JMdict 系词条
    （JMdict / Jitendex）就取它的词头 + 读音（`jmdict`），否则 `local`；其余不同键进候选（封顶 256）。
  - 收口：app 内弹窗栈 = `DictionaryPopupController`（构造时给 `lookupSource`，自监听，键 = (层, 查词代次)，换词 / 原地跳转 /
    热槽复用都换代次）；应用外覆盖窗 = `GlobalLookupController`（键 = (根查词代次, 卡 id)，来源按路由 / 宿主模块）；首页
    查词结果区（定下的查词才算：记历史 / 自动朗读 / 显示缓存结果）与串流查词面板各自持一个 `LookupEventSessionSet`；
    互联对端「记查词历史」= `recordInstant`（停留 0，来源 other）。
  - 来源：阅读器 / 漫画 / PDF = reader；视频三页 = video；texthooker / 串流 / 游戏内查词卡 = galgame；首页 / 系统取词弹窗 /
    覆盖窗热键查词 = global；复习页 = srs_review；其余（歌词、浏览预览、网页浏览器、伴屏、互联对端）= other。
  - 写入：`LookupEventRecorder.instance` 由每个会画查词结果的引擎入口（`main.dart`、`popup_main.dart`、伴屏面板）
    `attachLookupEventRecorder(container)` 接到 `lookupEventSinkProvider`：写进本机制卡落的那份复习库，经
    `SrsNoteWriter.recordLookup`（主进程本地写；只读的辅助进程经写入中继 `recordLookup` 转交主进程）。
  - 守卫：`fushi/test/build/lookup_event_recorder_guard_test.dart`。
  - 未覆盖（登记，不是这次的遗漏）：✓ 菜单「仍要添加」与高级制卡收下的卡不关联到查词（只记查词本身）；网页视频 / 远程视频的后台
    制卡、覆盖窗的后台制卡没有落地句柄，关联为空；`fushi_server` 的互联 host 不记（无 app 复习库装配）。

### C. 捐赠内容上传
- 导出（与 `.revlog` 同一套 id 映射）：卡片的词（全部原文，黑名单见上）+ 全部查词事件（相对天 + 当日毫秒）。
- 加密：age 格式（`age-encryption.org/v1`），收件人只认原生后量子混合公钥 `age1pq1…`（ML-KEM-768 + X25519，stanza
  `mlkem768x25519`，即 age >= 1.3 `age-keygen` 的默认密钥；所有者 2026-12-11 拍板从 X25519 改成后量子，那时还没上传过任何内容，
  不留 X25519 兼容）。经典 X25519 / tag / ssh / 插件收件人内核一律拒收，没有降级路径。在 Rust 内核里加密；公钥是 app 内常量（训练账户生成，见 D）。
- 上传 `PUT /v1/srs-donations/:donorId/content`（Bearer donorKey，body = age 密文，≤ 64 MiB，魔数 `age-encryption.org/v1`，头 `x-donation-revlog-updated-at` 对齐，
  头 `x-donation-content-gen` = 这次上传依据的状态里的内容撤回代号 `contentGen`），存 R2 `srs-donations/<donorId>.<obj>.content.age`（每次上传一个新对象，
  迁移 0036），占捐赠配额池；不进 anki-rwkv feed；`DELETE` 撤回一并删。提交行时同时比对对齐的 `.revlog`、当前对象与撤回代号，期间被撤回 / 取代的上传
  回 409（`content_revoked` / `revlog_changed` / `side_changed`）并只删它自己写的对象——在途上传不可能在用户关掉之后把内容写回去。
- 单独删除 `DELETE /v1/srs-donations/:donorId/content`（Bearer donorKey，幂等）：撤回代号 +1、删对象、字节还给捐赠池、清 `content_*` 列，`.revlog` 与附加文件不动，
  回状态（同 GET，不再带 `contentBytes` / `contentUpdatedAt`）；管理端内容清单随即不再列它。用户在捐赠页关掉这一项时 app 立即调（见下「客户端实现」）。
- 自用拉取：`GET /v1/admin/srs-donations/content`（Basic，清单；每条带内容密文与它对齐的 `revlog` / `extras` 的版本、ETag、路径）+
  `GET …/content/:donorId`、`…/:donorId/revlog`、`…/:donorId/extras` 逐个下载，脚本 `services/leaderboard/scripts/srs_content_pull.mjs` 落到本机数据目录：
  `<donorId>.content.age`（只有密文）、`<donorId>.revlog`、`<donorId>.extras.json.gz`（有才有），以及版本文件
  `<donorId>.content.meta.json` = `{"updatedAt": <内容版本 ms>, "revlogUpdatedAt": <它对齐的 .revlog 版本 ms>}`、
  `<donorId>.revlog.meta.json` = `{"updatedAt": <.revlog 版本 ms>}`（训练端拿它们核对三样是同一版；对不上的跳过）。
  按 ETag 增量，下载回的 ETag 必须等于清单里的；`.revlog` 换了或服务端已没有附加文件时本地旧附加文件先删；撤回、或清单里没了
  （用户关掉 / `.revlog` 重传后还没补传）的捐赠者，本地全部文件（含版本文件）一起删。
- **明文格式**（age 解密后的字节；训练端 `tool/rwkv_train/fushi_rwkv_train/content.py` 按此读，改格式就升 `version` 并两边同改）：
  gzip 压缩的 UTF-8 JSON，与附加文件（`docs/srs-donation-data-format.md` §5）同风格**按列存**：

  ```json
  {
    "format": "fushi-srs-donation-content", "version": 1,
    "appVersion": "3.4.0+3400", "exportedAt": 1765432100000,
    "nextDayAt": 1765479600, "utcOffsetMin": 540, "rolloverHour": 4,
    "kindNames": ["word", "private", "none", "excluded"],
    "keySrcNames": ["jmdict", "local"],
    "sourceNames": ["reader", "video", "galgame", "global", "srs_review", "other"],
    "cards": {
      "id":       [1234567890123, 1234567890124],
      "kind":     [0, 1],
      "headword": ["食べる", null],
      "reading":  ["たべる", null],
      "chars":    [3, 17],
      "scripts":  [5, 8]
    },
    "lookups": {
      "day":        [-30, -30],
      "msInDay":    [3600000, 3612000],
      "kind":       [0, 0],
      "headword":   ["食べる", "飲む"],
      "reading":    ["たべる", "のむ"],
      "chars":      [3, 2],
      "scripts":    [5, 5],
      "keySrc":     [0, 1],
      "source":     [0, 0],
      "dwellMs":    [5200, 800],
      "cardId":     [1234567890123, null],
      "candidates": [null, [["呑む", "のむ"]]]
    }
  }
  ```

  - `nextDayAt` 与同一份 `.revlog` 的 `next_day_at` 相同（秒）。相对时间：`day` = 以 `nextDayAt` 为「明天」起点的复习日序号
    （−1 = 导出当天，与数据格式文档 §4.1 同一套），`msInDay` = 该复习日起点之后的毫秒（0 ≤ msInDay < 86 400 000）；
    绝对时刻 = `nextDayAt*1000 + day*86400000 + msInDay`，所以能与 revlog id 精确比先后（泄漏规则要「严格晚于作答」）。
  - `cards`：`.revlog` 的 `cards` 里每张卡一行，`id` 与 `.revlog` 同一套 53 位映射，按 `id` 升序。`kind`（查 `kindNames`）：
    `word` = 有词，`headword` / `reading` 是原文（`reading` 可为 null）；`private` = 黑名单②命中（邮箱 / URL / 带分隔符电话），
    只传属性、`headword` / `reading` 为 null；`none` = 取不到词（句子卡等），都为 null（`chars` / `scripts` 可有可无）；
    `excluded` = 用户在捐赠页排除的牌组 / 卡片，除 `id` 外全为 null。
  - `chars` = 词头的 Unicode 码位数；`scripts` = 位掩码：1 平假名、2 片假名、4 汉字、8 拉丁字母、16 数字、32 其它。无词时为 null。
  - `lookups`：全部查词事件，按绝对时刻升序（同刻按事件 id），不打乱。`kind` 取 `word` / `private`（同一黑名单②作用于查词词头）/
    `excluded`（黑名单①：关联到被排除的卡，或词键与任一被排除的卡相同——见下）。`excluded` 行只有 `day` / `msInDay` / `source` / `dwellMs`，
    `headword` / `reading` / `chars` / `scripts` / `keySrc` / `cardId` / `candidates` 全为 null。
    `keySrc` / `source` 是名表下标；`dwellMs` 原值不截断；`cardId` 是这次弹窗里制的卡（同一套 id 映射；卡被排除或不在 `.revlog` 里时为 null）；
    `candidates` 是其余候选词键 `[headword, reading|null]` 的列表或 null（等于被排除的词的候选丢掉）。不含事件 id、书名 / 视频名 / 游戏名。
  - 名表照上面完整写出；读者一律按名表查下标含义，遇到不认识的名字 / `version` 拒读。
- 捐赠页：词与查词数据一项，默认开、可关；同意文案写明只 Fushi 自用、不给 anki-rwkv、撤回删不掉已训练进权重的部分；已捐赠者升级后提示一次，确认前不传。
- **客户端实现**（2026-12-11，按代码定下的细节）：
  - 导出：`packages/fushi_engine/lib/srs/apkg/srs_donation_content.dart`（`buildSrsDonationContent` / `SrsDonationContentEncoder`）。
    卡的 id 与范围取同一次导出的 `SrsRevlogDatasetExport.cardSources`（与 `dataset.cards` 逐行对齐，不另算映射）。
    **词 = 笔记缓存的 `term_key` / `reading_key`**：内核按笔记类型的单词 / 读音字段算好的那一份（去 HTML / 注音括号 / 空白、全角 ASCII
    转半角、小写；查词弹窗的复习标记与制卡查重用的也是它），Dart 不另写「哪个字段是词」的判据；`reading_key` 空 = `reading` null。
    查词的 `headword` / `reading` 是查词事件里记的原样（JMdict 词条键或本机词典结果）。
  - 名单（牌组 / 逐卡，含撤销与清空）一变，服务端已有的内容文件立即删（`DELETE …/content`），下次更新捐赠时按新名单重传；没删成的记待办，启动 / 回到前台 / 查捐赠状态时补删（2026-12-24 拍板，`srs/donation/srs_donation_exclusions.dart`）。
  - 黑名单①分牌组与逐卡：捐赠页「排除的牌组」（含子牌组，偏好 `srs_donation_content_excluded_decks`）；逐卡排除在
    浏览页的批量操作里做、随复习库同步（`donationExcludedCardNotes`）。承诺是「排除的牌组里的词不出设备」，所以不只 `cards` 列：这些牌组里的**全部**卡（含没复习过、不在
    `.revlog` 里的）的词在内存里收成一张表，查词关联到其中的卡、或词键与其中任一张相同就标 `excluded`；其余查词的候选里等于它们的丢掉。
    词键比较前两边都过 `srsDonationWordKeyFold`（全角 ASCII 转半角、小写、片假名转平假名、去空白）；词头相同且读音相同或任一边读音未知
    即算相同（宁可多藏）。同词头不同读音是另一个词，照常传。没被排除的牌组里有同一个词的卡，那张卡的词照常传（它不属于被排除的牌组）。黑名单②（`srsDonationTextIsPrivate`）：邮箱、URL（`scheme://` 或 `www.域名`）、带分隔符的电话号码
    （三段及以上数字、段间空格 / `.` / `-` / 括号 / 长音符 `ー`，数字共 9～15 位、末段至少 3 位；日期 `2024-12-11` 与 ISBN 不算），全角 ASCII
    先转半角；词头或读音任一命中即 `private`，查词候选里命中的那个候选丢掉。
  - 加密：Rust `native/fushi_fsrs/src/donation_seal.rs`（age 0.13 的 `age::pq::Recipient`，关掉默认的 `legacy` 特性——经典收件人的
    加密在编译期就不存在；C 入口 `ffsrs_age_encrypt`，ABI 9，收件人非法 / 非后量子回 `AGE_ENCRYPT_BAD_RECIPIENT`），Dart
    `FfiFsrsEngine.ageEncrypt`（抛 `SrsAgeRecipientException`）。与 age v1.4.0 Go CLI 的互通由 `#[ignore]` 测试
    `donation_seal::tests::decrypts_with_the_age_cli` 实测（`FUSHI_AGE_CLI_DIR=<age 解压目录> cargo test --profile quick --lib --
    --ignored decrypts_with_the_age_cli`）。训练端解密：钉版的官方 age v1.4.0 CLI（`tool/rwkv_train/age_pin.json`，见 D），身份经 stdin
    （`-i -`）喂入、明文经 stdout 读回内存，不用 pyrage、不用插件。明文只在导出 isolate 的内存里，落盘与上传的只有密文。
  - 收件人公钥：app 常量 `fushi/lib/src/srs/donation/srs_donation_content_recipient.dart` `kSrsDonationContentRecipient`（必须是
    `age1pq1…`，守卫 `srs_donation_content_recipient_test.dart` 经内核核对），**null = 训练账户后量子密钥还没生成**，这时整项「暂不可用」、只传 `.revlog` 与附加文件，没有占位密钥。
  - 上传顺序 `.revlog` → 附加文件 → 内容文件（`SrsDonationClient.uploadContent`）；后两者失败不算捐赠失败，密文留在
    `srs_donation_pending/<donorId>-<updatedAt>-<contentGen>.content.age` 待补传（补传时服务端版本——`.revlog` 的 updatedAt 与撤回代号——变了就作废）（用户之后关掉了就删掉不传）。
  - 关掉这一项立即删服务端的内容文件（`deleteSrsDonationContent` → `SrsDonationClient.deleteContent`，同时丢掉待补传的内容文件）：
    服务端确认没捐过就只记偏好；否则删成了才记「不包含」。删失败开关保持开、偏好不变，页上出失败说明与「重试」——偏好始终与服务端上
    有没有这份数据一致。已是「不包含」而服务端还留着（旧版本关掉时不删）的，页上出「立即删除」一行。
  - 同意：偏好 `srs_donation_content_choice`（0 没选 / 1 包含 / 2 不包含）。新捐赠者页上默认开，按下「捐赠」即记成「包含」；
    服务端确认捐过（或状态不明）且没选过的，一律不带，页上出选择卡（「包含并更新捐赠」整份重传 / 「不包含」），首页横幅
    `SrsDonationPromptKind.content` 提示一次（`srs_donation_content_prompted`），与旧格式提示一样不受「以后再说」/「不再提示」挡。

### D. 本机训练环境（RTX 5090）
- 独立 Windows 账户 `fushitrain`（一次性提权脚本创建）；age 私钥在该账户下生成、DPAPI 保护，只导出公钥。
  私钥是原生后量子身份（`AGE-SECRET-KEY-PQ-1…` / `age1pq1…`，ML-KEM-768 + X25519，2026-12-11 拍板），由钉版 `age-keygen.exe` 生成、
  经 stdout 直接进 DPAPI。早先的 X25519 私钥用 `retire_identity` 作业（`config.confirm` 必须等于当前 `recipient.txt`）移到
  `secrets\retired\`（不删）、删 `recipient.txt`，再 `keygen` 出后量子私钥（客户端从未用旧公钥加密过）。
- age 实现只有一个：官方 age v1.4.0 Windows CLI，钉在 `tool/rwkv_train/age_pin.json`（zip SHA-256
  `127128b0b996b289f83515cf623665c720260cbfbb3546fbf5954e5f50b7b45f`，另钉 `age.exe` / `age-keygen.exe` 各自的 SHA-256）。提权脚本
  （含 `-DeployOnly`）下载、校验、只解出这两个程序装到 `D:\fushi-train\tools\age\`（属主 Administrators，fushitrain 与操作者只读执行）。
  作业只在这个固定路径找它（不走 PATH）、每次调用前重算 SHA-256，`PATH` 只含该目录；私钥经 stdin（`-i -`），分片 / 内容明文只经管道，
  不落盘。插件型收件人在起进程前就拒收，身份只收原生 `AGE-SECRET-KEY-…` 行，所以任何 `age-plugin-*` 都不会被执行。
- 训练经以该账户运行的计划任务执行：内存中解密 → 张量，不落明文；日志只有指标。数据目录只放密文。
- Python venv + 支持 Blackwell 的 PyTorch CUDA；端到端冒烟：合成数据 → 加密 → 解密进内存 → 训练几步。
- 目录：`D:\fushi-train\{venv,secrets,public,data,runs}`。`data\donations\` 放 `<donorId>.content.age`（`srs_content_pull.mjs` 默认落点）以及同一脚本一起拉的同名
  `.revlog` / `.extras.json.gz`（anki-rwkv feed 里本来就公开给第三方的复习记录，不算词与查词数据）和版本文件
  `.content.meta.json` / `.revlog.meta.json`（见 C「自用拉取」）；`secrets\` 只给 `fushitrain` 读写；
  `public\recipient.txt` 是 age 公钥（`age1…`），即 C 里 app 内常量的来源。
- 计划任务执行的是**部署副本** `D:\fushi-train\code\run_task.ps1`（提权脚本 `-DeployOnly` 从已提交的 `tool/rwkv_train` 复制，拒绝部署有未提交改动的目录），
  `code\`、`venv\`、`python\`（基础解释器副本，fushitrain 读不到 `wrds` 用户目录里的 Python）属主 Administrators、非提权进程只读，
  代理不提权就改不了任务实际执行的代码与依赖；部署即审查关口。作业文件（`jobs\pending\*.json`）严格校验、不带任何路径。
- 私钥备份（2026-12-11 拍板）：Shamir 2-of-3（GF(256) 逐字节，`fushi_rwkv_train/shamir.py`），任意两名持有人可恢复，单份不泄露任何信息。
  `backup_identity` 作业（fushitrain 内）在内存里 DPAPI 解出私钥、拆分、每份用对应持有人的 age 公钥加密，写
  `public\backup\<setId>\{<name>.share.age, manifest.json}`（manifest 含 `identityRecipient` 供恢复时校验）；
  `backup_upload.ps1`（wrds、非提权）推到私有 GitHub 仓库（默认 `hajisensai/fushi-train-key-backup`，非私有即拒绝）。
  持有人用 `age-keygen -o fushi-backup-key.txt`（age >= 1.4 默认后量子 `age1pq1…`）生成密钥，只交公钥；作业经钉版 CLI 加密，
  也收 X25519 `age1…` 与原生 `age1tag1` / `age1tagpq1`（同一条调用路径）；插件型（`age1yubikey1…`）拒收，因为要在持钥账户里执行插件程序。
  恢复：`restore_prepare` 作业生成一次性后量子恢复传输密钥并公布其公钥 → 持有人（装 age >= 1.4）用 `recover_share.py decrypt --to` 在本机经管道
  解出自己那份并改加密给传输密钥（分片明文不落盘）
  → 操作者 `recover_share.py make-job` 生成 `restore_identity` 作业 → fushitrain 合并、校验公钥等于 manifest、只在无现存私钥时写入、删传输密钥。
  含分片的作业文件在作业开始时原地覆写成 `{"kind","scrubbed":true}`，runner 移到 `done\` 的副本里没有分片。私钥明文只出现在 fushitrain 作业进程内存里。
- 代码在仓库 `tool/rwkv_train/`。边界说明：保护目标是代理按常规读文件 / grep 只见密文；能改训练代码的代理理论上仍可让任务泄漏，靠代码审查。
