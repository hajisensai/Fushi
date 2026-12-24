## BUG-6482 · YouTube 制卡的静态截图固定取 360p
- **报告**：2026-12-25（用户：反馈 V3wN-M6hXm，YouTube 制卡截图很糊）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/youtube_source_resolver.dart` 的 `_pickMiningVideoUrl` 为了让动图 / 片段好裁，`miningVideoUrl` 固定挑低档流；`fushi/lib/src/mining/youtube_clip_miner.dart` 的 `buildRequest` 把它当唯一画面源，`fushi/lib/src/mining/immersion_mining_engine.dart` 抽静帧也从它抽，于是「截图长边最多 N 像素」设多大都只有 360p。
- **[x] ① 已修复** — `pickYoutubeStillVideoUrl` 按截图长边上限挑够用的最低一档（都不够取最高档；上限 0 = 原图，按 1920 取）；`ImmersionMiningRequest.stillSource` 只供抽静帧，抽不出来退回制卡流；直裁（网页档 / 手机 / 扩展）与原生播放器的 YouTube 播放都给它。
- **[x] ② 已加自动化测试** — `fushi/test/mining/youtube_still_source_test.dart`、`fushi/test/mining/youtube_clip_miner_test.dart`。
- **备注**：动图 / 片段仍用低档流。远端蓝光制卡走 host 的 640px 转码，要改互联协议，不在这次。
