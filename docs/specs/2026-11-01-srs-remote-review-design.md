# 远程复习（在已配对设备的复习库上刷卡）

日期：2026-11-01　状态：已实现

## 1. 目标

已配对的互联客户端**不下载卡组**，直接在互联主机的复习库（Fushi SRS）上刷卡。互联主机是开着互联服务的
任意一台 Fushi——电脑、手机、平板都可以，文案与代码一律说「已配对设备 / 互联主机（host）」，不说「电脑」。

排队、FSRS / RWKV 排程、模板渲染、写日志全在主机的 Rust 内核与 `SrsDbStore` 里做；客户端只拿到正在看的那张卡
需要的数据，媒体按需拉。

**远程复习与本机复习功能一致**（所有者 2026-11-01 拍板：「不应该和在手机上刷卡一模一样吗」）。做法不是另写一个
精简版复习页，而是把**本机的复习页及它能打开的页面原样跑在一个远程实现的复习库上**：查词、复习中编辑笔记、
AI 字段、卡面缩放、手势、手柄、自定义学习、卡片菜单（挂起 / 埋 / 旗标 / 重置 / 改到期 / 换牌组）、浏览器、
牌组设置、修改历史、换笔记类型、撤销……都是同一份代码。

它是**附加模式**，不替代复习同步 v2（`2026-10-25-srs-sync-v2-design.md`）：

| | 完整同步（v2） | 远程复习（本文） |
|---|---|---|
| 客户端存什么 | 完整操作日志 + 全部媒体 | 只缓存看过的卡的媒体 |
| 主机不在线 | 照常离线刷，回头再合 | 刷不了（明确报错，不吞答案） |
| 适合 | 主力设备 | 空间小的设备、临时设备 |

所有写入落在主机的操作日志里，之后照常经 v2 同步到其它设备。

## 2. 结构

```
客户端                                           互联主机
SrsReviewPage / SrsNoteEditorPage / ...           FushiSyncServer
   │ ref.watch(srsStoreProvider)                    │ POST /api/srs/remote/call
   ▼                                                ▼
SrsRemoteStore (implements SrsDbStore) ──HTTP──▶ SrsRemoteStoreService ──▶ 主机的 SrsDbStore
SrsRemoteMediaStore (extends SrsMediaStore) ─GET /api/srs/remote/media/<名字>─▶ 主机的 SrsMediaStore
```

- **`SrsRemoteCollectionScope`**（`srs_remote_review_page.dart`）：一个子 `ProviderScope`，把
  `srsCollectionProvider` 覆盖成 `SrsRemoteStore`（`srsStoreProvider` 在作用域里为 null，两者只经
  `srsCollectionScopeOverrides` 一起换）、`srsMediaStoreProvider` 覆盖成媒体缓存，并重新覆盖依赖它们的
  派生 provider（`srsCardAudioOutputProvider`；Riverpod 2.6 子作用域里派生 provider 不重覆盖就仍读根作用域的值）。
  本机专属的 `srsRwkvServiceProvider` / `srsAppRuntimeProvider` 置 null（`srsRwkvStatusProvider` 换成主机 RWKV
  状态的影子 `SrsRemoteStore.hostRwkv`：「等 RWKV」的进度 / 错误 / 就绪后重排 / 重试都经主机），`srsRevisionProvider` /
  `srsLocalWriteProvider` 由作用域自己的变更流（`srsStoreChangeFeedProvider`，订阅远程库的 `changes`：回包信封里主机的
  修订号一动就发一条，来源 `remote`）派生——别的设备改了正在显示的卡，远程复习页同样重读；`remote` 不要推送，本机的互联推送不会被主机上的写入唤醒。
- **`SrsCollection`**（`packages/fushi_engine/lib/srs/srs_collection.dart`，2026-11-29 架构重构 K1 起）：复习会话
  可达能力的窄接口，本机 `SrsDbStore` 与远程 `SrsRemoteStore` 两个实现。可达页面的参数类型是它，用了接口之外的
  成员编译不过（最初的设计是 `implements SrsDbStore` + `noSuchMethod`，没覆盖的成员到运行时才抛，已删）。
- **操作目录 `SrsCollectionOp`**（`srs_collection_ops.dart`）：每个过线的操作登记一次——线上名、请求 / 回包类型、
  两个方向的编解码、是不是写。客户端 stub 与主机分派表都从它取；握手回包的 `ops` 列出主机支持的操作名（线格式第 5 代起必带；
  没带的是更旧的主机，握手就按「主机需要升级」拒绝，不为它留退路）。以前静态派发的扩展方法靠 `SrsRemoteForwarding` 转发，现在那几个能力是接口方法。
- **`SrsRemoteStoreService`**（`packages/fushi_engine/lib/srs/srs_remote_store.dart`，纯 Dart，无头服务端也能挂）：
  分派表对 `SrsCollectionOp` 穷举（缺一臂编译不过），每个处理函数是「读主机 `SrsDbStore` → 交目录编成线格式」。没有写后回调：远程写入落在主机的库上，库自己的变更流
  （`SrsDbStore.changes`，来源 `local`）让主机的界面重读、把这笔写入推给别的设备（app 的 `SrsStoreChangeFeed`、
  无头服务端的 `ServerSrsProfile`）。

## 3. 协议

鉴权与其它互联端点相同（配对 token，HTTPS 时按配对指纹钉证书）。主机在 `GET /api/capabilities` 声明
`srsRemoteStoreV1: true`；复习模块关着时不声明、端点 404。

- `POST /api/srs/remote/call`，体 `{profile?, op, args, request?, tz?}`。`tz` 是客户端设备此刻的 UTC 偏移（分钟）：
  「今天」的时区取用户手上那台设备，主机按它算这次调用的日界（每日上限、到期计数、作答日志记下的偏移）；
  翻日时刻仍取 profile 同步的那一份。向后兼容、不动能力位：旧客户端不带 → 按主机偏移；旧主机不认 → 忽略，
  同样按主机偏移；越出 UTC−12:00…+14:00 的整数当没带（客户端也不发），不是整数回 `bad_request`。
- 回包信封 `{profile, rev, fp, tt, now, ts, sched, rwkv, rk?, dev, result}`：主机 profile uid、复习库版本、排程指纹、
  牌组树标签、主机此刻 / 时间源、排程是否可用、RWKV 是否就绪、RWKV 的准备状态 `{p: 阶段, d, t, e?}`（主机没有
  RWKV 运行时或是老主机时不带）、主机在同步集合里的设备 id、操作结果。主机 RWKV 就绪不推进 `rev`：客户端在
  「等 RWKV」的界面开着时每 2 秒握手一次，就绪后重排；「重试」是操作 `rwkvStart`（不是库的写入，不走幂等 id）。
  客户端每次回包都吸收信封：`now()` 按主机时钟偏移算（日界、到期显示与主机同口径）。
- `GET /api/srs/remote/media/<名字>`：媒体字节。
- 错误：`{error: stale | profile_changed | unavailable | bad_request | unknown_op | failed}`。
- 回包不合契约（缺字段 / 类型不对 / 认不得的枚举值）由客户端判定：解码器抛带路径的 `SrsRemoteWireError`，
  `SrsRemoteStore` 统一换成机读码 `bad_response` 的 `InterconnectHostError`（`SrsRemoteBadResponse`），页面与其它
  远程失败走同一套文案和「重试」（`srs_load_error.dart` 的 `SrsLoadErrorView`）。同一批解码器在主机上解请求体时
  落成 400 `bad_request`。线格式解码器里不留未校验的 `as`。

### 3.1 线格式

线格式的代见 `srs_remote_generation.dart`：V1（`/api/srs/remote/`，协议 3）→ V2 第 4 代（`/api/srs/remote2/`，
请求体 `g: 4`，搬 `entity_views` 原料、客户端物化）→ **V2 第 5 代**（2026-11-29，本节；前缀不变，`g: 5`，能力位
`srsRemoteStoreWire: 5`）。两端先按能力位判定，对不上明确提示该升级哪一边（V1 / 第 4 代主机 →「主机需要升级」）。

- 笔记 / 笔记类型 / 牌组搬主机内核读命令算好的视图（`SrsKernelView`，线上 `{id, e, v, f?}`：修改记录、内核算好的
  寄存器 + 视图、笔记的字段正文），客户端经与本机库同一份解码（`SrsKernelView.deck` / `noteType` / `note`）得到
  视图——客户端不物化，内置类型的代码默认值也由主机内核填好。
- 版本标签取主机内核 `entity_views` 的 `tag`：笔记类型按引用里的标签缓存，牌组树按信封 `tt` 缓存，没变不重拉。
- 每个操作的请求键名与回包形状由线格式金样钉住（`srs_collection_ops_test.dart` 的请求 / 回包金样，
  `srs_remote_store_test.dart` 的回包骨架）；改它们 = 换代。
- 卡片行、复习日志、卡片历史（`SrsCardHistory.toWire/fromWire`）、排程预览、渲染结果、排队状态、自定义学习、
  同步 v2 结果各有编解码（`SrsRemoteWire`）。

### 3.2 正确性要点

1. **幂等**：写操作带客户端生成的 `request`（每次一个，重发不变）。主机按它缓存最近 256 个写操作的回包，并对
   进行中的同 id 请求去重；连接层失败（回包丢了）客户端用同一个 id 重发一次，主机只写一遍。缓存在内存：主机进程在
   「写完、回包丢了」与「重发」之间重启才会漏掉，此时作答走到下一条的陈旧判定，不会重复记账。
2. **陈旧卡**：客户端记下取卡时该卡的 `lastLogId`（基线），作答带 `checkBase + base`。主机现读卡片行比对，不一致
   （别的设备 / 主机自己刚复习过、卡被删 / 挂起）回 `stale`。客户端作废基线、抛 `SrsCardChangedError`，复习页提示
   「这张卡刚在别处复习过，已跳过」并按最新状态重新排队——不记日志，也不会卡在这张上。其它写操作清掉对应卡的基线。
3. **配置切换**：请求带客户端上次看到的 profile uid，主机期间切换了 → `profile_changed`，不把写入记进另一份配置。
4. **作答时刻**：排程与日志用主机收到作答的时刻（与本机「在评分这一刻重算」同口径）；`durationMs` 两端都截到
   `kSrsMaxAnswerDurationMs`。
5. **撤销**：`SrsDbStore.undo` 原样转发，语义与本机一致。

### 3.3 媒体

卡面引用的媒体名是内容哈希（`SrsMediaStore.contentName`），同名即同内容、永不变，客户端缓存按名字存：
`<临时目录>/srs_remote_media/<hostId>/`。`renderCard` 之前把这张卡引用的媒体拉进缓存，卡面仍经
`SrsMediaStore` 读本地文件，卡面渲染、`[sound:]` 播放、图片拦截一行不改；漏拉的（脚本动态引用）在 `load` 时补拉。
非法名字不发请求。

## 4. 一致性守卫

一致性先由类型保证：页面拿 `SrsCollection`，两个实现与主机分派表缺一个成员 / 一臂都编译不过。守卫只管类型管不到的：

1. `packages/fushi_engine/test/srs/srs_collection_ops_test.dart`：分派表每一臂绑的是它自己那个操作；线上的名字与
   读写分类只增不改（存量名冻结在测试里）；线格式金样（每个操作的请求字面量、目录定形状的回包字面量）；请求编码
   再解码得到原请求；不可信请求在解码时被拒。真主机回包的骨架金样在 `srs_remote_store_test.dart`。
2. `fushi/test/srs/srs_collection_scope_guard_test.dart`：没有 `implements SrsDbStore` / `noSuchMethod` 的冒充实现；
   客户端不手写操作名；子作用域换库只经 `srsCollectionScopeOverrides`；压页面一律经 `srsPushPage`。

加一个远程能力：`SrsCollection` 加方法、`SrsCollectionOp` 加一项、主机分派表加一臂、金样表加一臂（都对目录穷举，缺了编译不过）。连着还没有它的同代主机时客户端按握手的 `ops` 得知，直接报 `unknown_op`。

## 5. 入口与边界

入口（2026-11-07 起，BUG-4233）：复习首页本机牌组下面的「已配对设备」分区。打开复习页时探测声明了
`srsRemoteStoreV1` 的已配对主机，每台一组（没有就不出分区）：组头是设备名、连接状态与三色计数，点开是主机的牌组树
（与本机同一个行组件，可折叠；折叠只是本机界面状态，不写回主机）。点牌组 / 播放进复习页；行菜单（长按 / 右键）有
自定义学习、浏览该牌组、牌组设置；组头「⋯」有添加笔记、浏览、刷新。「立即同步」顺带重新探测。原来同步菜单里的
「复习已配对设备的卡组」与「选主机 → 牌组列表」两层页面已删除。

首页缓存（2026-11-07）：主机列表、会话与牌组摘要在 app 级持有，再进页面先画上次的数字、后台用已有会话重读；牌组摘要
连同读到 / 探测的时刻落盘到设备本地偏好 `srs_home_paired_cache`（格式就是线格式：牌组树的 `SrsEntitySource` +
牌组行，`SrsRemoteWire.deckCache` / `deckCacheFrom`），冷启动第一次进复习页也先画缓存再握手。探测结果有效期 15 分钟
（`kSrsPairedProbeTtl`）：过期的已知主机进页面时自动重探，关了远程复习 / 离线的从分区去掉；不在分区里的主机（新配对、
上次没应答）每次进页面都探。关掉互联 / 本机切成服务端时缓存清空。

**没有代理的（属于「管理这份收藏」而不是「刷卡」，到主机上做）**：

- 牌组的新建 / 改名 / 移动 / 删除 / 折叠、导入、同步设置与冲突中心、单词音频补全——即完整的本机牌组列表页
  `SrsDeckListPage` 的管理功能；
- 牌组设置里的「立即优化参数」：优化跑在主机的复习运行时上，作用域里 `srsAppRuntimeProvider` 为 null，按钮不可用；
- 卡面查词弹窗里的制卡：制卡目标是本机的制卡配置（本机的复习库 / Anki），不会写到主机；
- 无头服务端（`packages/fushi_server`）尚未挂 `srsRemoteStoreProvider`，只有 app 当主机时提供远程复习。

不新增 FFI：主机侧每个操作仍是原来那次 `SrsDbStore` 调用。
