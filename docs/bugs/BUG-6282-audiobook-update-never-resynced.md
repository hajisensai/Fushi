## BUG-6282 · Changed audiobook (added chapters, new subtitles) never reaches the interconnect peer
- **报告**：2026-12-19（用户：生成的有声书补做章节后，服务器和手机还是旧的那一版）
- **真实性**：✅ 真 bug。互联 sweep 的有声书文件同步只比「两端有没有音频」：
  `fushi/lib/src/sync/sync_orchestrator/audiobooks.part.dart` 的 `computeKeyUnionDiff`
  只产出「本机有、host 没有 → 推」与「host 有、本机缺 → 拉」，两端都有就当已同步。于是
  第一次上传之后本机再改（有声书制作台补做章节、换字幕），host 永远停在第一次上传的那一版；
  `putRemoteAudiobook` 全仓只有这一个调用点，没有别的路径会重传。反方向同理：host 换了
  内容，client 只在书架上显示「对端有更新」，sweep 不跟。推送后还把下载记录直接作废
  （`forgetRemoteAudiobookRevisionAfterPush`），本机无从知道 host 上那份是不是自己推的。
  云通道同一机制（`syncAudiobookPackages` 书文件夹里已有包就跳过），本轮未改，见备注。
- **[x] ① 修复** — 对齐记录（`interconnect_audiobook_revisions`）从「下载时 host 的版本」
  扩成一对版本（host 的 + 本机的，`localRevision`，旧记录照读），下载与推送后都记；
  唯一判定 `decideRemoteAudiobookUpdate`（`remote_audiobook_revision.dart`）：只有本机改过
  → 推，只有 host 改过 → 拉，都改过 → 都不动并报告，没有可用记录 → 只记对齐点。
  sweep 的推 / 拉列表并入这两类（`_planAudiobookUpdates`）。同类的几处一并修掉：
  - 早已分叉（升级前两端就不同、从没记过对齐点）：host 清单加 `contentFingerprint` 与
    逐音频文件的 `contentAudioSignatures`（`fushi_engine/lib/sync/audiobook_content_fingerprint.dart`：
    签名 = 这个文件全部 cue 的章节、句序、时长、文本；没 cue 的文件退回扩展名 + 字节数。
    不含路径、修改时刻与音频容器格式，跨设备可比，按内容版本缓存）。没有对齐点时指纹相同
    才记对齐点；不同时一端的签名多重集严格包含另一端的（加了章节的扩充）就自动取大的那份
    （推或拉，不丢内容），谁也不包含谁才是冲突，不再静默当成一样。
  - 冲突记进同一条记录（`conflictRevision`），只报一次；书架菜单在「下载更新」旁加
    「保留本机这份」（`keepLocalForConflict` + 当场跑一次互联同步，sweep 照常推）。
  - 推送记录当场写：host 在 PUT 应答头 `X-Fushi-Content-Revision` 回导入后的版本
    （旧 host 退回读一次清单），中途取消不再丢掉已推几本的记录。
  - 换 host 键的归并（`host_keyed_state.dart`）以前重建记录只带 source + rev，把本机版本
    丢了：改用 `withSource`，全部字段保留。
  - 正在播的书 sweep 这一轮不拉（`SyncAudiobookPlayback` 端口）；书架「下载更新 / 重新
    下载」与同步对比页下载先停播放再覆盖。
  - 重新导入（host 收推送、client 更新 / 重下）把旧版本不再用的、本书受管目录里的文件
    交回收器（`_discardSupersededFiles`，账本不管的旧 token sidecar 也算）。
  - 「上传有声书文件」开关说明改成双向，并说明每台设备都要打开（17 种语言）。
- **[x] ② 自动化测试** — `fushi/test/sync/remote_audiobook_update_decision_test.dart`
  （判定真值表、记录编解码）；`fushi/test/sync/sync_orchestrator_live_audio_test.dart`
  「BUG-6282」八条（真 host：补章节后推、host 换字幕后拉、冲突 → 保留本机这份 → 推、
  同内容首次对齐、早已分叉且本机是扩充 → 自动推、早已分叉互不包含 → 冲突 → 推、正在播的书
  推迟拉取、PUT 应答带版本），每条都多跑一轮确认不来回重传；拉取后两端指纹与签名相等。`fushi/test/sync/audio_package_reimport_stale_files_test.dart`
  （重新导入清旧文件：受管目录内的清、目录外的留、同包重导什么都不删、受管区域交回收器）。
  `host_keyed_state_test.dart` 断言换键归并保留整条记录。
- **备注**：
  - 真冲突（谁也不是谁的扩充）不自动选边：谁新无从得知（版本只能跟本机自己比，包解出来
    的修改时刻也不可信），交用户在书架上二选一。
  - 收端把 AIFF 转成 FLAC 不影响指纹（cue 不变，`audio_package_aiff_transcode_test.dart`
    断言两端指纹与签名相等）；只有没对齐过、没 cue 的书转过格式时才会被判成不同，最坏多
    一次冲突提示。
  - 云通道（Dropbox / OneDrive / WebDAV / SFTP）的有声书包同一类问题，本轮没改：云通道的
    有声书是只上传、整书导入时才拉，改它要动书级变更清单，单独提。
  - 同类未改：本机换字幕 / 重新转录时字幕改了名，旧 `.tokens.jsonl` sidecar 不归账本管、
    会留下（账本只跟踪路径列，派生的 sidecar 不在内）。要在 fushi_core 账本层解决，单独提。
