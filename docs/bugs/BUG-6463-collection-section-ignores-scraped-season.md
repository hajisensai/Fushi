## BUG-6463 · 合集分栏照没核对过的目录季号，与刮削绑定不是同一季
- **报告**：2026-12-24（#5764 第二轮审查，审查方只读了代码）
- **真实性**：✅ 真 bug。分栏的派生键来自 `parseVideoPath`，目录上写着季号就采纳；刮削核对后把文件绑在另一季时，`packages/fushi_engine/lib/media/collections/collection_section_loader.dart` 仍按目录分栏：`Best Anime S02/[Sub] Show - 01.mkv` 绑在 S1E1，却显示在第 2 季那一栏。
- **[x] ① 已修复** — 分栏的唯一读取入口 `loadCollectionSections` 一族：路径上的季号只是线索（`LocalEpisodeKey.hint`）、而刮削已经把文件绑到某一季的，派生键改用那一季（新查询 `getScrapedVideoSeasons`）。文件名写着季号、目录就是以作品命名的不变；手动分栏与手动季集指定仍最优先。合集里本机与远端配对（详情页、库页、首页、侧栏速览）的本机一侧改用同一判据 `localVideoSeason`，不含手动分栏。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_matching_contrast_test.dart`「分栏与分集绑定同一季」；`fushi/test/media/collections/collection_episode_local_remote_merge_test.dart`（配对与详情页槽）。
- **备注**：没有数据库可问的纯路径解析（目录里找字幕、下载落库排序、原盘导入）仍按目录季号。只有一边刮削过时（host 刮过、本机没有，或反过来），两边的季号仍可能不同，同一集还是两张卡：host 下发的分栏分不出来自目录名还是刮削结果。
