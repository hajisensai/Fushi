## BUG-6445 · 季号只写在目录名上时，刮出来的分集绑不到文件
- **报告**：2026-12-24（#5757 拆分协调器时记录的可疑规则，用户要求修）
- **真实性**：✅ 真 bug。同一个季号有两套判据：资料编到第几季看文件名、父目录、祖父目录（`packages/fushi_engine/lib/media/video/metadata/video_scrape_identity_policy.dart:464` `videoScrapeParsedSeason`），文件绑到第几季只看文件名、缺省第 1 季（`packages/fushi_engine/lib/media/video/metadata/video_metadata_database_store.dart:34` `localEpisodeKeyFor`）。`Show Season 2/[Sub] Show - 01.mkv` 的资料是第 2 季、文件去第 1 季找，一集都绑不上；TMDB 主源则绑到首季的同号集上，多季目录的合集会串季。暂定索引、字幕目标、识别词偏移、分集 NFO 也各自按文件名缺省第 1 季。
- **[x] ① 已修复** — 目录上明写的季号收成唯一判据 `directorySeasonOfVideoPath`（`video_filename_parser.dart`），`localEpisodeKeyFor` 与上述各处都从它取；资料合完后由 `resolveCardEpisodeOverrides` 按资料核对：季号只来自目录、资料里没有这一季、整部作品又只有这一个季号时按第 1 季（`The 4th Season/`）；目录以裸数字结尾只在去掉数字正好是作品名时才算季号（`Babylon 5/` 不算）。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_matching_contrast_test.dart`「目录季号」组走完整刮削流程（Bangumi / MAL / AniDB / TMDB 主源 × 多种目录写法）；另有 `fushi/test/media/video/video_filename_parser_test.dart`、`scraped_subtitle_targets_test.dart`、`video_nfo_reader_test.dart`。
- **备注**：已入库的作品重刮后按新规则重绑。
