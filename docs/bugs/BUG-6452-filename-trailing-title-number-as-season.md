## BUG-6452 · 文件名里作品名末尾的数字被当成季号
- **报告**：2026-12-24（修 #5764 时自查反例发现）
- **真实性**：✅ 真 bug。`[Sub] Babylon 5 - 01.mkv` 被解析成 `Babylon` 第 5 季第 1 集：规则引擎（`native/fushi_compute/src/parse/media_name.rs` 的末尾裸数字规则）把作品名末尾的数字直接当季号输出，不标明它只是线索，`localEpisodeOfPath` 只能当成文件名明写的季号，分集绑不上。
- **[x] ① 已修复** — 规则引擎给季号标明来源（`ParsedName.season_is_trailing_number`，ABI 12）；Dart 侧 `season` 只放明写的，末尾裸数字放 `trailingSeason`，作为线索接进 `LocalEpisodeKey.hint`，由 `judgeVideoSeasons` 跟资料核对后才生效（目录线索排在它后面）。下载、去重与整理没有资料可核对，共用 `VideoReleaseSeasons` 一份判据：先照已绑定的文件、订阅的季、已有文件所在的季，再看数字是不是作品名，已有的集不重下、不换目录。字幕候选的裸数字同样只是线索。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_trailing_number.part.dart`（真实刮削流程）、`fushi/test/media/video/download/video_download_subscription_service_test.dart` 与 `video_download_pipeline_service_test.dart` 的「末尾裸数字」两组、`fushi/test/media/video/subtitle/subtitle_season_fact_test.dart`、`packages/fushi_compute/test/media_parse_ffi_test.dart`。
- **备注**：资料条目本身叫 `Show 2` 的作品，重刮后卡片从第 2 季变成第 1 季（用户已接受），进度、手动指定与核对过的绑定保留。整个作品名就是数字的（`86 - 01`）规则引擎读不出作品名和集号，是另一条既有限制。
