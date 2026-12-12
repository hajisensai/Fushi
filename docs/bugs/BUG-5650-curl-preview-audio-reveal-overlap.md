## BUG-5650 · 卷页翻页时纸下面露出的是同一页（与上一页叠在一起），有声书播放中出现
- **报告**：2026-12-01（用户：Android 小说阅读器卷页模式，有声书播放中，卷起的纸下面有时不是下一页，而是和正在翻走的那页重叠；文字页与插图页都出现）
- **真实性**：✅ 真 bug。卷页准备阶段 `curlPreview` 把正文瞬时落到相邻页，覆盖层盖着截下的原页卷动；有声书跟读每换一句就经 `highlightSentenceAudioCue → revealAudioCue → scrollToRange → _alignRangeToPage` 揭示当前句，而 `_alignRangeToPage`（`fushi/lib/src/reader/reader_pagination_scripts.dart:3331`）不看 `_curl`，在预览期间照样 `setPagePosition` 把正文写回当前句所在的**原页**——纸下面露出的就是纸本身那一页。同类的两个延后写入者（`reapplyImageLateAnchor`、`_realignRevealTarget`）早已对 `_curl` 做了延后处理，唯独揭示主入口漏了。截图里卷起的纸最左几列与纸下露出的最左几列是同一段文字，可佐证。
- **[x] ① 已修复** — `_alignRangeToPage` 在 `_curl` 存在时只记 `_curlLateAnchorPending` 并返回 false；回卷时 `curlRevert → reapplyImageLateAnchor` 按 `scrollToRange` 已登记的揭示目标补做落页，提交翻页时 `paginate` 作废（与 `_realignRevealTarget` 同一语义）。
- **[x] ② 已加自动化测试** — `fushi/test/reader/paged_settle_semantic_anchor_behavior_test.js` 场景 G（Node 真跑生产分页 shell）：预览中到达新的揭示（普通 / 跟读淡入两种）不写位置、预览状态不变；回卷后落到揭示目标、提交后保持已翻页。去掉修复时该场景红（`the reveal is deferred, not landed`）。
- **备注**：尚未在真机上复测原始失败路径（Android 卷页 + 有声书播放中手动翻页），待补。
