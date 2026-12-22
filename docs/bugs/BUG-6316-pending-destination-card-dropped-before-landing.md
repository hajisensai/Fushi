## BUG-6316 · 复习后台制卡还没写完就删掉持久暂存，退出或写入失败时卡丢失
- **报告**：2026-12-22（#5376 审查报告里的编号 6246；待定去向那处的修复思路取自 #5421）
- **真实性**：✅ 真 bug（沿代码路径确认，新增用例在旧代码上变红）。复习的后台制卡（`SrsBackgroundMining`）立刻回 `MineResult.queued`，卡只排在进程内存里，写完的结局在 `MineOutcome.landed`；而「持久待发队列」也用同一个 `queued`。删持久来源的三处都把两者当成一回事：`fushi/lib/src/anki/pending_mining/pending_mining_anki_repository.dart` `_replayThrough`（待定去向的行）、`fushi/lib/src/mining/video_mine_queue.dart` `_commitOne`（「看完再制卡」的暂存行与媒体）、`fushi/lib/src/pages/implementations/web_video_fushi_page.dart` `_mineQueuedRow`（网页重放队列）。写完前退出或写入失败，卡就没了，也没有失败提示可重试。
- **[x] ① 已修复** — `MineOutcome.settled()` 给出交接后的真正结局（等完 `landed`；没有 `landed` 的 queued 即持久队列，原样返回），三处都按它决定删行还是记失败留行。
- **[x] ② 已加自动化测试** — `fushi/test/anki/pending_mining_anki_repository_test.dart`、`fushi/test/mining/video_mine_queue_test.dart`、`packages/fushi_anki/test/mine_outcome_settled_test.dart`。
- **备注**：网页重放队列那处没有单独的用例（页面私有方法，依赖真实 WebView）。
