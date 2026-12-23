## BUG-6380 · 改完专名表「只重跑写法统一」，会把付过费的 AI 校对整个作废重来
- **报告**：2026-12-23（处理 PR #5494 审查意见时核对同一段代码发现）
- **真实性**：✅ 真 bug。从播放页生成字幕时，播放器里正对照着的其它语言字幕会作为「指定的参考」并进证据（`SubtitleEvidenceWithPinnedTracks`，来源身份随之变化）。专名表页发起的「只重跑写法统一」（`AppVideoSubtitleService.startConsistencyRerun`）给不出这份参考，管线 `video_subtitle_pipeline.dart` 的 `_loadEvidence` 按来源身份判成「证据变了」重新收集，指纹对不上，`resetVideoSubtitleJobFrom(proofread)` 把校对的批缓存清掉，整集重新请求 AI。
- **[x] ① 已修复** — 只重跑写法统一时直接用上次收好的那份证据，不看来源变没变；用没用其它语言字幕 / 专名表也逐集沿用任务记录。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/subtitle/asr_proofread/subtitle_frame_reference_test.dart`「只重跑写法统一：发起方给不出播放器里对照着的字幕，也不当成证据变了」。
- **备注**：画面参考开关也逐集沿用；校对用过的证据单独存一份（`evidence.proofread.json`），关 AI 再跑一遍不会换掉它。
