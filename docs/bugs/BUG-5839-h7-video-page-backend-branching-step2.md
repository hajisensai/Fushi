## BUG-5839 · h7-video-page-backend-branching-step2
- **报告**：2026-12-04（架构重构第 4 批 H7 复审，PR #4878）
- **真实性**：✅ 真问题（结构缺陷，非用户可见 bug）。H7 目标「播放页 State 不再按后端分支」在 PR #4878 只做到第一步：来源后端收成 sealed `VideoPlaybackBackend`（`fushi/lib/src/media/video/backend/video_playback_backend.dart`），客户端能力探测收进 `capability<T>()`，收藏来源身份 / 入库流判定 / 封面取图器成为后端方法。页面里仍有 172 处按后端类型分支或伸手拿后端句柄（2026-12-04 计数）：`_backend.remote != null/== null` 59、`_backend.rendersInWebPage` 38、`_backend.remote?.client/info/handedOverInfo` 34、`_backend.webSession/remoteDisc` 41。集中在 `fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart`（远端字幕存偏好 + 上报 host / 本机存库 / 内存应用三套例程，约 80 处）、`web_source.part.dart`（网页档功能例程，约 29 处）、`playback_remote.part.dart`、`video_fushi_page.dart`（布局 / 顶栏 / 设置面板按网页档分支）。sealed 穷举只覆盖起播、进度写入、换集落断点三处。
- **[ ] ① 未修复** — 根本方案（H7 第二步，一次做完）：
  1. 字幕存取策略对象：`VideoSubtitleStore`（远端：偏好键 + 上报 host / 本机：库行 `saveSubtitleSelection` / 播放列表 `updateSubtitleSource` / 原盘会话：只在内存）挂在后端上，页面的主 / 副字幕选择、关闭、删除、本机档登记、恢复只调它；远端 host 字幕端点（内嵌轨抽取、外挂下载、图形轨计时、整集音频）收成后端上的 `VideoSubtitleSourceProvider`。宜在 H3 `SubtitleTrackRef` 落地后做（同一批字段）。
  2. 网页档：`web_source.part.dart` 的功能例程抽成 `WebVideoPlaybackController`（持 `WebVideoSession`，经一个窄的页面宿主接口拿 setState / OSD / 控制条），挂在 `WebVideoPlaybackBackend` 上；页面的「视频区透明 + 外包站点视图、全屏是窗口全屏、没有本机小窗、制卡走页面快照」改成后端给出的呈现策略对象。
  3. 其余 `remote != null` 决策（剪辑导出是否问 host、截图路径、主题曲检测、遥控路径、clip 文件名……）逐条变成后端上的方法。
  4. 清理条件：`fushi/test/pages/video_page_backend_branching_guard_test.dart` 的四类基线全到 0，改成清零守卫后关闭本条。
- **[x] ② 已加自动化测试（只减不增）** — `fushi/test/pages/video_page_backend_branching_guard_test.dart`：能力探测类写法清零（出现即红）；上面四类按基线精确计数，新增即红、收掉须同步调低基线。
- **备注**：依赖顺序 H3 `SubtitleTrackRef` → H7 第二步（字幕策略）；网页档控制器不依赖 H3，可先做。纯结构重构，不改持久化格式与用户可见行为。
