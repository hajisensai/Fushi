## BUG-5812 · app 领域模型以字符串路径整行写回，本机解析不了的逻辑路径会被抹掉
- **报告**：2026-12-03（第 3 批 D2-core 复审第 5 轮删 `readPath` 时沿代码路径发现，非用户报告）
- **真实性**：✅ 真问题（沿代码路径验证）。D2-core 删掉了「解析不了就返回逻辑路径文本」的 `RootRegistry.readPath*`（设计 §3.1 无此回退），读者改用 `localPathOrEmpty` / `tryResolve`：本机解析不了（宿主没有该根 / 来源）时得到空串 / null。几处 app 领域模型把行读成**字符串路径**、改一两列后**整行写回**，路径列经 `toStored` / `toStoredNullable` 重写：解析不了的值会被写成「没有」。已知点：
  - `fushi/lib/src/mining/galgame_repository.dart` `galgamesCompanionFromEntry`（`replaceAll` / `addAll` / `updateEntry` 整行覆盖 `exe_path` / `workdir` / `cover_path`，模型来自 `GalgameEntry` 的 `localPathOrEmpty` 读出）；
  - `packages/fushi_engine/lib/mining/metadata/galgame_scrape_snapshot.dart` 撤销刮削时按快照里的本机封面路径写回 `cover_path`；
  - `packages/fushi_engine/lib/media/video/metadata/anidb_file_identity_store.dart` `save` 把读出的 `filePath` 写回；
  - `packages/fushi_core/lib/src/database/database_music.part.dart` 曲目撤销快照（`snapshot?.path`）写回。
  - `packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart` `_commitReplacedAudio`（换音频）改完音频两列后 `save(book)` 整行写回（`srt_path` / `cover_path` 跟着经字符串绕一圈）。
  D2-core 已修掉引擎侧的同类写回：`SrtBookRepository.save` 限定只给新建、改作者走 `setAuthor`、重导入字幕走 `patchByUid`（`reader_media_source.dart`、`srt_book_reimport.dart`）；`GalgameEntry` 的空 exe（仅元数据游戏）不再 `toStored('')` 抛错。
  实际触发面很窄：app 上登记了全部受管根，来源删掉时库里的值已改判（`rehomeStoredPathsOfSource`），运行期解析不了只剩「Android 落选书库根消失」与「库从别的宿主搬来、还没经 D2-backup 换根」两种。
- **[x] ① 已修复**（第 3 批 D2-app，PR #4842）— 写回一律传库里原来的 `StoredPath`，不经本机路径绕一圈：
  - `galgamesCompanionFromEntry(entry, {current})`：路径列在视图模型里没改（与 `current` 读出的本机值相同）就写回 `current` 的原值；`setGames` / `addAll` / `updateEntry` 都带上现行（`updateEntry` 读与写同一事务）。
  - `GalgameScrapeSnapshot` 存执行前 `cover_path` 的逻辑路径（JSON 键 `cover`，本机路径 `coverPath` 由它派生），撤销原样写回；换键前持久化在 `ai_agent_actions` 里的旧载荷（`coverPath` 记本机路径）按本机路径换算读回。
  - `AnidbFileIdentityRecord.filePath` 改成 `StoredPath?`，读出 / 补集信息写回都是库里原值。
  - `SrtBookRepository._commitReplacedAudio` 改走 `patchByUid(audioPaths:)`，只写音频两列。
  - `database_music.part.dart` `startMusicPlayEvent` 经核实**不是**读改写：它只插入新播放事件；回放最近播放时本机解析不了的事件路径直接不进列表（`music_history.dart` `musicPlayItemOfRecent` 里 `tryResolveNullable(e.path) == null → return null`），不会把解析不了的值写成新行，库里已有的事件行不被改写。
- **[x] ② 已加自动化测试** — 各登记一个本机没有的来源（`StoredPath.inSource(999, …)`）造行，经模型改别的列写回，断言路径列原样：`fushi/test/mining/galgame_repository_test.dart`（`updateEntry` / `setGames` / `addAll`，外加真改的列照新值写）、`packages/fushi_engine/test/mining/metadata/galgame_scrape_snapshot_test.dart`（撤销写回原逻辑路径 + 旧载荷读回）、`packages/fushi_audio/test/audiobook/srt_book_replace_audio_test.dart`（换音频不动字幕 / 封面列）；`AnidbFileIdentityRecord` 的类型改动由 `fushi/test/media/video/anidb_hash_identity_service_test.dart` 覆盖。
- **备注**：编码 / JSON 路径列（`PathValueConverter`，Dart 类型是 `String`）读出时解析不了的单个元素保留逻辑路径文本（`root_registry.dart` `resolvePathValue`），整列写回无损，所以不在本 bug 的数据丢失面里；把这 8 列的 Dart 侧换成元素为 `StoredPath` 的类型化模型（跨 fushi_core / fushi_engine / fushi_audio / app 全部消费者并重跑 build_runner）是独立的结构改动，第 3 批 D2-app 没做，已写进 PR #4842 的待拍板项。
