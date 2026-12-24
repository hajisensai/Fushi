## BUG-6446 · 续作条目经 TMDB 补充后同一集出现两遍
- **报告**：2026-12-24（#5757 拆分协调器时记录的可疑规则，用户要求修）
- **真实性**：✅ 真 bug。AniDB / MAL 一个条目是一个 cour，TMDB 常把几个 cour 排成一季。`packages/fushi_engine/lib/media/video/metadata/video_metadata_merge.dart:954` `_mergeSeasons` 按「同季号同集号」把 TMDB 整季并进续作卡片：首季的分集 id 与简介贴到续作的同号集上，续作自己的集又以 TMDB 编号追加一遍，于是同一集一条空、一条绑着文件。与 BUG-6397（两个第 1 季互相覆盖）机制不同。
- **[x] ① 已修复** — TMDB 资料先经 `TmdbCardNumbering` 换算成卡片编号再合并，切片来自映射表，没有时由 `inferTmdbSeasonSlices` 凭集名认位置；原来事后按切片补集的 `fillSeasonsFromTmdbSlices` 随之删除。按整季集号命名的文件、用户钉在旧编号上的分集走同一换算。「只补不删」的一轮里，已换编号且没绑文件的旧行按分集 id 清掉。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_matching_contrast_test.dart`「续作不与 TMDB 整季重复」组（含重刮旧数据、观看进度、用户钉死的分集）；`fushi/test/media/video/metadata/video_metadata_database_store_test.dart`（旧行清理）。
- **备注**：旧的重复空集重刮后清掉；只补不删的一轮里，本轮资料没提到的旧空行仍会留着，等资料取全的一轮再清。
