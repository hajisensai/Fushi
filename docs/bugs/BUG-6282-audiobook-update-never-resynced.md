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
  sweep 的推 / 拉列表并入这两类（`_planAudiobookUpdates` / `_recordAudiobookPushes`）。
- **[x] ② 自动化测试** — `fushi/test/sync/remote_audiobook_update_decision_test.dart`
  （判定真值表、记录编解码）；`fushi/test/sync/sync_orchestrator_live_audio_test.dart`
  「BUG-6282」四条（真 host：补章节后推、host 换字幕后拉、冲突、首次对齐），每条都多跑
  一轮确认不来回重传。
- **备注**：
  - 首次对齐：两端都已有、从没记过对齐点的书，第一轮只记下当时两端的版本、不传输——
    这一刻之前谁新无从得知。升级前就已经分叉的书要手动处理一次（书架「从对端下载更新」，
    或在对端删掉后重新同步）。
  - 冲突只能经书架「从对端下载更新」选对端那份；「用本机这份覆盖对端」没有入口，交维护者
    决定要不要加。
  - 云通道（Dropbox / OneDrive / WebDAV / SFTP）的有声书包同一类问题，本轮没改：云通道的
    有声书是只上传、整书导入时才拉，改它要动书级变更清单，单独提。
  - host 导入新的一版时不清旧文件（改名过的章节文件会留在 host 的有声书目录里），与
    书架「重新下载」同一行为，另行登记。
