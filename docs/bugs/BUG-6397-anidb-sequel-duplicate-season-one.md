## BUG-6397 · anidb-sequel-duplicate-season-one
- **报告**：2026-12-23（性能专项复核时读代码发现，不是用户报告）
- **真实性**：✅ 真 bug。2026-12-24 用假资料源走完整刮削流程复现（第 2 季整季不见），没有用真实 AniDB 应答。AniDB 主条目是续季且带特典时，资料里有两季（第 1 季和特典季）。`packages/fushi_engine/lib/media/video/metadata/video_metadata_merge.dart:340` 的 `remapStandaloneVideoMetadataSeason` 只处理单季资料，于是主季仍叫第 1 季；`video_source_scrape_coordinator.dart` 的 `_expandMalSeasons` 再补进同系列的首季，也是第 1 季。同一份资料里出现两个第 1 季，整季替换时后一条盖掉前一条，两季的分集混成一季。
- **[x] ① 已修复** — `remapStandaloneVideoMetadataSeason` 改看唯一的正片季（`soleRegularSeasonOf`，第 0 季不算），带特典的续季照样改到本地季号，特典季原样保留。随 BUG-6445 一起修。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_matching_contrast_test.dart`「主条目是带特典的续季、合集里还有首季：季号各自唯一」与「AniDB 续季带特典：主季改到目录季号，特典季不动」。
- **备注**：「只补不删」时先来那条的分集丢失是同一批改写带来的另一问题，已在互联首次落地的 PR 里修好并有测试（`remote_landing_batches_test.dart`），与本条无关。
