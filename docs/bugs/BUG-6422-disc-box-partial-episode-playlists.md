## BUG-6422 · disc-box-partial-episode-playlists
- **报告**：2026-12-24（用户：视频库截图，「这一堆原盘怎么还没整合」——《ガールズバンドクライ》BD 七卷各成一个 `UMXX_108x` 合集）
- **真实性**：✅ 真 bug。真盘结构 `<发布>/Vol.N/UMXX_108x/BDMV`，没有盘内标题。第 2～7 卷 `00001.mpls` 是两集连播（47.5 分）、`00002.mpls` 只播其中一集；第 1 卷只有一集，`00001` = 正片 + 6 秒、`00002` = 正片。三个根因：
  - 切集：`packages/fushi_engine/lib/media/video/bluray/bluray_episode.dart` 的 `blurayPlaylistSharesAnchorClips` 只要有一段正片被别的播放列表引用就不切。这里只有一集另有播放列表，整卷因此不切：库里「01」是两集粘在一起、「02」是其中一集的重复，盘也因为没有分集而进不了并组。
  - 重复：`bluray_disc.dart` 的 `selectBlurayTitles` 只按「片段集合 + 总时长」完全相同去重，只差 6 秒的两条当成两集。
  - 目录：`disc_release_set.dart` 的 `discFolderSegmentIndex` 只跳 `BD` 这类介质包装，`Vol.1/UMXX_1082` 的发布目录被认成 `Vol.1`，作品目录名既进不了并组键，也进不了刮削检索词。
- **[x] ① 已修复** — 切集改用 `blurayPlaylistSplitBlocked`：每一集都另有播放列表、或是诱饵时才不切。`selectBlurayTitles` 加第 5b 步，只差一分钟以内零头的重复留完整的那条；`BlurayDisc.duplicatedTitle` 给出重复关系，导入器据此把存量行就地改成对应那一集（进度、统计留在行上），已有行时折算进度后回收，原盘菜单播到它也绑到那一集。盘目录认 `Vol.N/<盘卷标>`；单盘分组键已落库，用冻结的 `discOrganizeKeyNames` 保持不变。只有一集的那一卷（`isSingleEpisodeVolume`）跟着同名剧集组并进来并占一个集号（`collection_season_groups.dart` 的 `_DiscEpisodeShape`）。用户库 30 张真盘只读对比改动前后的规划：只有这七卷变了，并成一组共 13 集。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/disc/disc_box_set_test.dart` 组「卷号目录里套着出厂编号目录、只有部分集另有播放列表」与刮削检索词一条；`packages/fushi_engine/test/media/video/bluray/bluray_episode_test.dart` 的切集判据。
- **备注**：存量的七个单卷合集是 `user` 来源，按既有拍板不自动拆，重扫后各记一条待确认建议，用户同意后移空自删。两张音乐特典 BD（`棘アリ` / `棘ナシ CD+BD`）是单独的商品，仍各自一个合集。同类一并修了：`棘ナシ` 的「01」是 11 支 MV 的连播，多带一段 6 秒的 `00017` 就没被「全部播放」判据挡掉；`_isPlayAllOf` 改为忽略不到一分钟的零头，没看过的存量连播行回收。
