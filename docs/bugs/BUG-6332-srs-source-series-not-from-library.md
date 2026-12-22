## BUG-6332 · 复习出处的系列只看卡上存的名字，旧卡与散开的视频仍按集分组
- **报告**：2026-12-22（应用内反馈 MCJLSBR5Wg）
- **真实性**：✅ 真 bug。系列名只在制卡那一刻由播放页写进出处（`fushi/lib/src/pages/implementations/video_fushi/lookup_mining.part.dart` 的 `_playlistTitle`，不是从播放列表打开时为空），浏览分组 / `src:`（`native/fushi_fsrs/src/store/browse.rs` `source_series`）、统计制卡来源（`store/stats.rs` `sources_json`）与「只复习这一作」（`store/study.rs` `CustomStudy.source`）全只认这份快照。更早制的卡、单独打开的视频、之后才建 / 改名的合集都归不进系列。
- **[x] ① 已修复** — 系列名改由宿主的视频库推导：`packages/fushi_engine/lib/media/video/video_series_index.dart` 按整文件 sha256 与库 uid 给出「媒体 → 系列名」（主合集名，判据与视频库折叠同一份；没有合集用刮削到的剧名），内核读出处时套上（`store/series.rs`），浏览、`src:`、统计同一口径；「只复习这一作」改按这一组的笔记出卡。卡上存的系列名只在库里没有这部视频时才用。出处寄存器与缓存列不改、不回填，合集改名随下一次查询生效。app 与服务端都接了。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/srs/srs_video_series_index_test.dart`、内核 `the_library_series_index_regroups_existing_cards`、`browse_and_stats_ask_once_for_a_new_series_revision`、`library_series_titles_override_the_stored_source_titles`。
- **备注**：既不在合集里、也没有刮削资料的视频仍单独成组。库里只有采样指纹（`osh:`）的大文件，要等后台算完整文件哈希，按哈希记出处的旧卡才认得出。远程复习按主机的视频库分组。
