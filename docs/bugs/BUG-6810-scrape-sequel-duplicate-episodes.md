## BUG-6810 · 续作条目经 TMDB 补充后同一集出现两遍
- **报告**：2026-12-24（#5757 拆分协调器时记录的可疑规则，用户要求修）
- **真实性**：✅ 真 bug。AniDB / MAL 一个条目是一个 cour，TMDB 常把几个 cour 排成一季。`packages/fushi_engine/lib/media/video/metadata/video_metadata_merge.dart:954` `_mergeSeasons` 按「同季号同集号」把 TMDB 整季并进续作卡片：首季的分集 id 与简介贴到续作的同号集上，续作自己的集又以 TMDB 编号追加一遍，于是同一集一条空、一条绑着文件。与 BUG-6397（两个第 1 季互相覆盖）机制不同。
- **[x] ① 已修复** — TMDB 资料先经 `TmdbCardNumbering` 换算成卡片编号再合并，切片来自映射表；没有时由 `inferTmdbSeasonSlices` 凭集名认位置，只认能唯一定位的集名（几季都叫 `Chapter 1` 的不算；集号也相同时要求播出日对上；集名对上而播出日对不上是反证），全部证据指向同一处且不少于重叠部分的一半。集名认不出（语言不同）时看播出日序列，要求逐集对上且只有一处对得上。续作条目、分集或映射表拉取失败的一轮不算取全，库里那一季的分集与集名都保留；补充资料拉取失败时，主源取全了的季仍由主源说了算，有文件落在主源没有的季上才不算取全；续作没写集数时按它已经列出来的集折算，仍说不清（或条目已从资料源下架）的，只有每个文件都落到分集上、补充资料又取全了才算取全。原来事后按切片补集的 `fillSeasonsFromTmdbSlices` 随之删除。按整季集号命名的文件、用户钉在旧编号上的分集走同一换算；界面读手动指定一律取 `getPinnedVideoEpisodes`（文件现在绑的那一集），不再显示旧编号。绝对集号折算不出来的提醒与「资料没取全」改到全部绑定步骤走完再判。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_matching_contrast_test.dart`「续作不与 TMDB 整季重复」「季号来源与位置证据」「undecided」组；`fushi/test/pages/video_episode_binding_dialog_test.dart`（对话框初值）。
- **备注**：旧的重复空集由资料取全的一轮整体替换清掉。资料没取全的一轮只补不删，旧空集会多留一轮；第一版修法里按分集 id 挑着删的步骤已去掉，它会误删带着错 id 的另一集。
