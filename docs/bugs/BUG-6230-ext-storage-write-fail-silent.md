## BUG-6230 · ext-storage-write-fail-silent
- **报告**：2026-12-16（用户：Mac Chrome 插件制卡「入队失败」，「开始制卡」也会突然停掉）
- **真实性**：✅ 真问题，触发条件是环境、缺陷在扩展。Mac 磁盘 22:02～23:07 写满（0 GB），Chrome 扩展存储 LevelDB 23:00:19 报 `Compaction error: IO error ... Unable to create writable file` 后停在粘滞错误态，`chrome.storage.local.set` 全部 reject，直到重启浏览器（23:29 用户重启后恢复）。扩展的两处缺陷：① 入队写盘失败只报笼统「入队失败」，底层错误被丢掉（`tools/browser-extension/bridge-shim.js:270`、`side-panel.js:963`）；② YouTube 批量生成 `fushiRunYoutubeQueue`（`tools/browser-extension/background.js:1161`）里队列读写一抛就冲出循环，结果 toast 都不弹，表现为「生成突然停了」。
- **[x] ① 已修复** — 入队写盘失败提示「浏览器存储写不进去（底层错误）+ 腾空间、重启浏览器」（新键 `mine_enqueue_storage_failed`，页面弹窗 / 侧栏两路）；批量生成遇存储失败就地停下（成功的卡出不了队，继续只会下次重制），弹常驻提示说明原因与已制张数（`gen_stopped_storage_failed`）。
- **[x] ② 已加自动化测试** — `tools/browser-extension/youtube-queue-background.test.js`「browser storage that cannot be written stops the batch…」；`web-video-mine.test.js` 入队写盘失败带底层错误、其它原因仍报笼统失败。
- **备注**：恢复操作是腾出磁盘空间后重启浏览器（或在扩展页重新加载扩展）。Mac 盘满的来源见磁盘自动清理日志 `~/Library/Logs/fushi-disk-autoclean.log`。
