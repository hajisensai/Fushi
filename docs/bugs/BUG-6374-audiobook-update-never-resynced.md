## BUG-6374 · Changed audiobook (added chapters, new subtitles) never reaches the interconnect peer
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
  - 早已分叉（升级前两端就不同、从没记过对齐点）：host 清单加跨设备可比的
    `contentFingerprint`（`fushi_engine/lib/sync/audiobook_content_fingerprint.dart`）。没有
    对齐点时指纹相同才记对齐点，不同就是冲突，不再静默当成一样；旧 host 不报指纹、无从
    比较时什么都不做。
  - 冲突记进同一条记录（`conflictRevision`），只报一次；书架菜单在「下载更新」旁加
    「保留本机这份」（`keepLocalForConflict` + 当场跑一次互联同步，sweep 照常推）。
  - 推送记录当场写：host 在 PUT 应答头 `X-Fushi-Content-Revision` 回导入后的版本
    （旧 host 退回读一次清单），中途取消不再丢掉已推几本的记录。
  - 换 host 键的归并（`host_keyed_state.dart`）以前重建记录只带 source + rev，把本机版本
    丢了：改用 `withSource`，全部字段保留。
  - 拍板 pr5408（选 a）的三处根治：
    - 正在播的书不被覆盖，两个方向都算：判据收进唯一的安装点 `SyncAssetPackageService`
      （开头问一次，换库的事务里再问一次），host 收推送时回 `423`、清单报 `inUse`；后台
      同步按「下一轮再来」处理，用户自己点的更新在新文件就绪之后才停播。
    - 整套切换：新的一版解到本书目录下独立的 `rev-*` 目录，核对齐了才在一个事务里换行与
      cue；之前任何一步失败，旧的一套（同名文件也算）一个字节不动。旧版本随后交回收器。
    - 对齐记录按来源（每台 host）各记一条（`RemoteAudiobookRevisionTable`，旧格式照读），
      跟一台同步不再盖掉另一台的。
    - 判定到切换之间内容又变了：推 / 拉都带「要替换的是哪一版」，对不上就拒绝（`412`）。
  - 复审后补上的（自动传输之后，下面每一条都会自动扩散到所有设备）：
    - 渲染途中被拉取：章清单（`*.tts-chapter.json`）随包走、装进版本目录，同步来的制作成品
      照样按章合并；现有的合不进去、又不是排任务时那一份（`TtsRenderJob.replaces`）时任务失败
      （`audiobook_changed`），不再静默整组替换。入库写库前再核对一次登记。
    - 内容版本（`r2-`）计入 cue 代次（重新匹配字幕只改库）、签逻辑路径（搬数据根、iOS 换容器
      不再变）；内容指纹（`f2-`）计入 cue 起止 / 锚点 / token 时间与文件抽样；只有一端版本变、
      而两端精确指纹相同就只记对齐点，不重传。含 AIFF / FLAC 的书指纹是近似的，仍照传。
    - 播放器占用从 `start()` 排队起算，到句柄放掉、断点落盘为止。
    - 只剩配对行的有声书按正文书的身份安装（占用、前提、cue 同一个键）；包里的资源名越出书
      目录、字幕书的 uid 与 URL 对不上都拒绝（host 回 `400`）。
    - host 清单带断点编码用的各文件时长（`fileDurationsMs`）：两端读成不同位置的断点本轮不交换。
  - 「上传有声书文件」开关说明改成双向，并说明每台设备都要打开（17 种语言）。
- **[x] ② 自动化测试** — `fushi/test/sync/remote_audiobook_update_decision_test.dart`
  （判定真值表、记录编解码）；`fushi/test/sync/sync_orchestrator_live_audio_test.dart`
  「BUG-6374」（真 host：补章节后推、host 换字幕后拉、冲突 → 保留本机这份 → 推、
  同内容首次对齐、早已分叉（含本机多一章）→ 冲突 → 用户选 → 推、正在播的书
  推迟拉取、PUT 应答带版本），每条都多跑一轮确认不来回重传；拉取后两端指纹相等。
  `packages/fushi_engine/test/sync/audiobook_staged_install_test.dart`（写库半途失败 / 缺文件 /
  正在播 / 判定后又变都不动旧的一套，上次被杀留下的半份会收掉）。`fushi/test/sync/audio_package_reimport_stale_files_test.dart`
  （重新导入清旧文件：受管目录内的清、目录外的留、同包重导什么都不删、受管区域交回收器）。
  `host_keyed_state_test.dart` 断言换键归并保留整条记录。
- **备注**：
  - 冲突不自动选边（多几章的那份也不自动赢）：谁新无从得知（版本只能跟本机自己比，包解出来
    的修改时刻也不可信），交用户在书架上二选一。
  - 收端把 AIFF 转成 FLAC 不影响指纹（cue 不变，`audio_package_aiff_transcode_test.dart`
    断言两端指纹相等）；没有 cue 的 AIFF 书转换后会被判成不同，最坏多一次冲突提示。
  - 云通道（Dropbox / OneDrive / WebDAV / SFTP）的有声书包同一类问题，本轮没改：云通道的
    有声书是只上传、整书导入时才拉，改它要动书级变更清单，单独提。
  - 同类未改：本机换字幕 / 重新转录时字幕改了名，旧 `.tokens.jsonl` sidecar 不归账本管、
    会留下（账本只跟踪路径列，派生的 sidecar 不在内）。要在 fushi_core 账本层解决，单独提。
