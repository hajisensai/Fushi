[根目录](../../CLAUDE.md) > [packages](../) > **fushi_core**

# fushi_core

## 模块职责

共享核心模块：定义 Drift SQLite 数据库 schema（版本以 `db_schema_version.dart` 的 `kFushiDbSchemaVersion` 为准；各版本迁移说明见 [fushi-core-schema-history.md](../../docs/agent/fushi-core-schema-history.md)，按需读）、表迁移逻辑、偏好键值编解码器（PrefCodec）、语言配置模型和文本选区模型。是所有其他 packages 的基础依赖。

## 入口与启动

- 库入口：`lib/fushi_core.dart`
- 数据库在 `lib/src/database/database.dart` 中通过 `FushiDatabase(dbDirectory)` 构造。开库是**后台 isolate 里的单次打开**（`_openFushiDatabase`，F8）：头部校验、侧车恢复阶梯、PRAGMA、版本门槛与失败分类在同一个 isolate 里一次做完，开好的连接原地交给那里的 drift 服务端；调用方 isolate 上没有同步 sqlite 调用，失败在 open future 上以类型化异常回来。不要再引入第二条开库生命周期（`createInBackground` 再开一次、调用方 isolate 上探测），守卫 `fushi/test/database/db_open_recovery_guard_test.dart`。
- 索引一律以 `@TableIndex` 声明在表类上（新装由 `createAll` 建全，迁移台阶调 `_createDeclaredIndexes`），不再手写 `CREATE INDEX` 清单。每次开库 `beforeOpen` 跑 `_reconcileSchemaShape`，按生成的 schema 补缺表 / 缺列 / 缺或走样的索引并记日志。守卫 `test/schema_upgrade_equivalence_test.dart`：v75 真实库（`test/fixtures/fushi_db_v75_schema.sql`）按生产路径升到当前版本后与新装库逐项等价、对账零补，且 `drift_schemas/drift_schema_v<当前版本>.json` 与生成 schema 同形——升 schema 后在本目录跑 `dart run drift_dev schema dump lib/src/database/database.dart drift_schemas/drift_schema_v<N>.json` 追加快照。
- PRAGMA 配置：`journal_mode=WAL`，`foreign_keys=ON`。

## 对外接口

- `FushiDatabase` -- 全部数据访问层，提供 media items / anki mappings / search history / audiobooks / audio cues / srt books / reader positions / bookmarks / reading statistics / preferences / dictionary metadata / epub books / book tags / profiles 等完整 CRUD API。
- `PrefCodec` -- 偏好值的 `encode<T>` / `decode<T>` 泛型编解码。
- `PrefKey<T>` / `PrefKeyFamily<T>` / `PrefKeyRegistry`（`lib/src/prefs/pref_key.dart`，架构重构 F1）-- 偏好键登记表的类型：键名 + 类型与编解码 + 默认值 + 正交策略（`PrefPolicy`：随 Profile、可同步、备份归属、设备本地、凭据、安装级）+ 类别（设置 / 状态）+ 动态键族；`lookup(String)` 反查、`policyOf(String)` 按「更严」合并命中的登记并叠加凭据形状兜底。app 的登记表在 `fushi/lib/src/prefs/fushi_pref_registry.dart`。
- `FushiTextSelection` -- 跨模块共享的文本选区数据模型。

## 关键依赖与配置

- `drift: ">=2.33.0 <2.34.0"` + `sqlite3` -- ORM 与 SQLite 绑定。**本包零 Flutter**（pubspec 不声明 `sdk: flutter`，包测试用 `package:test`）；SQLite 原生库由 `sqlite3` 3.x 的 build hook 作为 native asset 提供：app 随 `flutter build` 打包，服务端走 `dart build cli`；不要加 `sqlite3_flutter_libs`（只配 2.x，会多塞一份 SQLite）。
- `path: ^1.8.2` -- 路径处理。
- 代码生成：`drift_dev`（精确钉版，全仓只在本包声明，须与上面的 drift 系列成对，BUG-5615）+ `build_runner`，在本目录直接 `dart run build_runner build --delete-conflicting-outputs` 生成 `database.g.dart`（约 3～5 分钟），不需要隔离副本；升 drift 时同步改 drift_dev 钉版与守卫 `fushi/test/build/drift_codegen_pin_guard_test.dart` 的登记表。

## 数据模型

Drift 表（按功能分组，以 `database.dart` 的 `@DriftDatabase(tables: [...])` 注册清单为准）：

| 分组 | 表名 |
|------|------|
| 媒体 | `MediaOpenHistory`（v78 最近打开流，取代 jidoujisho 血统的 `MediaItems`） |
| 来源库 | `MediaSources` |
| Anki | `AnkiMappings` |
| 搜索 | `SearchHistoryItems` |
| 有声书 | `Audiobooks`, `AudioCues`, `SrtBooks` |
| 阅读位置 | `ReaderPositions`, `Bookmarks` |
| 阅读器渲染 | `BookCustomCss`, `RevealedImages` |
| 统计 | `ReadingStatistics`, `ReadingHourlyLogs` |
| 偏好 | `Preferences` |
| 剪贴板/活动 | `ClipboardHistory`, `ActivityEvents` |
| 词典 | `DictionaryMetadata`, `DictionaryHistory` |
| EPUB | `EpubBooks` |
| 标签 | `BookTags`, `TagAssignments`（v77 五张映射表合一，宿主逻辑外键）, `MediaPrivacyFlags`（v122 作品私密标记，同一套宿主键） |
| Profile | `Profiles`, `ProfileSettings`, `MediaTypeProfiles`, `BookProfiles` |
| 同步基线 | `SyncBaselines` |
| 视频 | `VideoBooks`, `VideoWatchStatistics`, `VideoHourlyLogs`, `VideoSubtitleGlossaries`（v119 字幕 AI 校对专名表，随备份「视频」类别，不进合并导入） |
| 收藏/制卡 | `FavoriteWords`, `FavoriteSentences`（v166，原偏好 `favorite_sentences` 的整段 JSON 搬成表）, `MiningStatistics`, `MinedSentences`, `LookupMiningCounters`, `WebMineQueue`, `PendingMineQueue`（后两张设备本地） |
| 合集/系列 | `MediaCollections`, `MediaCollectionItems`, `CollectionBookAliases`, `Series`, `ShelfEntries` |
| 互联 | `FushiPairedPeers` |
| 游戏库 | `Galgames`, `GalgameSources`, `GalgameSessions` |
| 删除墓碑 | `BookTombstones`, `StatisticsTombstones`, `CollectionMemberTombstones`, `BookTagMembershipTombstones`, `SyncDeletionTombstones` |
| SRS（v117） | 同步事件本体 `SrsEntities`, `SrsFieldEdits`, `SrsReviewLogs`, `SrsUnknownEvents`（随备份走，合并导入走 SRS 专用步骤）；本机状态 / 可重建缓存 `SrsEventLocal`, `SrsLocalState`, `SrsNotesCache`, `SrsCardsCache`, `SrsSentBatches`（v121，设备本地，不进备份、恢复后清空）。身份是 `profiles.uid` |

新增表（相对旧文档的 28 张补齐的 18 张）用途：

- `MediaSources` -- TODO-817 网络/本地来源库：一个媒体根扫描产出多本书/视频，敏感凭据绝不入 `configJson`。
- `ActivityEvents` -- 首页活动时间轴，每次 session 一行的精确时间戳事件流（read/watch/added）。
- `ClipboardHistory` -- 桌面剪贴板复制历史，供查词面板/瞬态浮窗的历史按钮读取。
- `MinedSentences` -- 制卡历史逐条记录（句子 + 跳回原文的定位锚点），供收藏夹跨媒体查看。
- `LookupMiningCounters` -- per-book 查词/制卡终身累加计数（区别于 `MinedSentences` 的滚动历史）。
- `Series` -- 旧「系列」容器，自 v38 冻结为遗留残留（勿再读写系列语义）。
- `ShelfEntries` -- 以 `(mediaType, entryKey)` 统管本地+远端条目的自定义排序权重与（遗留）系列归属。
- `MediaCollections` -- 统一合集容器（collection 无序 / playlist 有序，Jellyfin BoxSet/Playlist 式）。
- `MediaCollectionItems` -- 合集成员引用（复合键按合集去重，同一条目可属多个合集）。
- `CollectionMemberTombstones` -- 合集成员移出/合集删除墓碑，防跨端并集同步复活。
- `CollectionTagMappings` -- 合集 ↔ 标签 多对多映射（复用共享 `BookTags` 标签池）。
- `FushiPairedPeers` -- 互联（局域网配对）的 per-peer 授权凭据表，token 明文列存（红线：不进日志/明文导出）。
- `BookTombstones` -- 已删书墓碑，供备份「合并导入」跳过、避免复活已删的书。
- `StatisticsTombstones` -- per-book/video 统计删除墓碑，防 MAX-union 同步/备份把删掉的统计加回。
- `BookTagMembershipTombstones` -- 书/视频标签移除墓碑（LWW-element-set add/remove 裁决，防跨端复活/误删）。
- `SyncDeletionTombstones` -- sync 通道跨资产统一的删除墓碑（带发布状态，删除需双向确认、不静默传播）。
- `BookCustomCss` -- per-book 自定义 CSS 文本 + `updatedAt` 的跨端同步载体（LWW，`deleted`=重置墓碑）。
- `RevealedImages` -- 图片防剧透遮罩「已揭开」状态的持久真相源（书内 ↔ 图片库双向同步）。
- `Galgames` -- v55 galgame 游戏库真相源，取代旧偏好 key `galgame_library` 的 6 字段 JSON；TEXT 主键沿用旧微秒时间戳（封面文件名与之绑定）。
- `GalgameSources` -- 游戏元数据源纵表（`(gameId, source)` 复合键 + JSON 快照 + 上提的 score/rank），加数据源零 schema 变更。
- `GalgameSessions` -- 游玩会话事实表，由前台窗口计时器写入（脱离 hook 文本）。**刻意无统计投影表**，时长/次数/最后游玩一律现算 GROUP BY。
- `GalgameTagMappings` -- v59（BUG-1113）游戏 ↔ 用户标签映射（复用共享 `BookTags` 池）。**无 `addedAt` 时钟、无移除墓碑**：游戏是本机局域身份，整套游戏数据不进 live-sync 也不进备份合并导入，标签跟随宿主不跨端传播。与游戏**元数据标签**（bgm/vndb 刮削字符串）是两条正交轴。

迁移策略：`onUpgrade` 逐版本增量迁移，**最低可升级 schema 是 `kMinSupportedSchemaVersion`（v75）**——v2–v75 的阶梯（含 Hibiki 时代的 `hibiki.db` 改名与 `reader_ttu` / `sasayaki` / `hoshi://` / `s:hibikiServer` 等存量改写）已删除。低于门槛的库（含目录里只有改名前 `hibiki.db` 的情况）在任何迁移语句之前抛 `UnsupportedLegacySchemaException`，库文件原样保留，app 提示先装 `kLegacySchemaBridgeAppVersion`（v2.9.1，仍带完整阶梯）打开一次再更新；备份恢复 / 合并导入用 `checkSupportedSchemaVersion` + 文件头 `user_version` 在覆盖前做同样判定。降级（库比代码新）同样拒绝打开（`FushiDatabaseDowngradeException`），绝不重建。

## 测试与质量

测试位于 `fushi/test/database/` 下，覆盖：
- `migration_test.dart` -- 迁移路径验证
- `preferences_test.dart` / `pref_codec_test.dart` -- 偏好读写
- `epub_books_test.dart` / `audiobooks_test.dart` / `media_items_test.dart` 等 -- 各表 CRUD
- `concurrent_writes_test.dart` -- 并发写入
- `foreign_keys_test.dart` -- 外键约束
- `profiles_test.dart` / `reader_positions_test.dart` / `tags_test.dart` 等

## 相关文件清单

- `lib/fushi_core.dart` -- 库入口
- `lib/src/database/database.dart` -- 数据库定义与 CRUD
- `lib/src/database/database.g.dart` -- 生成文件（勿手动修改）
- `lib/src/database/tables.dart` -- 全部表定义
- `lib/src/database/pref_codec.dart` -- 偏好编解码
- `lib/src/models/fushi_text_selection.dart` -- 文本选区模型

## 变更记录 (Changelog)

- 2026-05-23: 初始文档生成。
