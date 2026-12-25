## BUG-6500 · 媒体服务器入库合集在播放器选集面板里只有当前集有封面
- **报告**：2026-12-25（应用内反馈 wM3vFDboGz「emby播放时选集没封面，合集内其实已经有了」、YVMCfIrjw2，GitHub #5424）
- **真实性**：✅ 真 bug。两处叠加：
  - `fushi/lib/src/media/video/media_server/media_server_library.dart` `buildMediaServerLaunch`：连播成员取自入库规格的快照，快照落库时剥掉了带令牌的封面地址，重开时只有起播那一集经详情换成了带封面的条目。
  - `fushi/lib/src/pages/implementations/video_fushi_page.dart` `_initRemote`：远端连播的选集条目只读成员自带的 `coverUrl`，不认本机库里的行，所以合集选集页在用的分集剧照、集名、进度、合集横图都没进面板。在线视频源入库集走同一条路，每集显示的都是同一张作品海报。
- **[x] ① 已修复** — 成员封面地址按当前服务器现拼（不发请求）；选集条目带上成员的库行 `memberRowUid`，剧照 / 封面来源 / 集名 / 进度 / 分栏与合集选集页同一份。取图顺序：手选封面 > 剧照 > 服务器分集图 > 作品海报 > 合集横图。手机遥控选集同步。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/media_server/media_server_library_test.dart`（每个成员都有封面地址、详情仍只取一次）、`fushi/test/media/video/video_episode_rail_stills_test.dart`（取图顺序）
- **备注**：未在真实 Emby 服务器上复测。
