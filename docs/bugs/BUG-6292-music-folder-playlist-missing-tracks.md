## BUG-6292 · 按目录生成歌单漏歌：按来源选曲且已登记目录不重扫
- **报告**：2026-12-22（集成 PR #5478 独立复审）
- **真实性**：✅ 真 bug，两处根因：
  - `fushi/lib/src/media/music/music_folder_playlist.dart` 按 `sourceId` 选曲。来源互相嵌套时，同一首曲目的 `sourceId` 归最后扫到它的来源（`writeMusicScanBatch`），目录下的曲目会挂在别的来源名下而漏掉。
  - `fushi/lib/src/pages/implementations/music/music_library_page.dart` 直接调 `addLocalFolderAsSource`，目录已登记时只返回 duplicate、不扫描，上次扫描后放进去的文件进不了歌单。音乐页「添加文件夹」与拖入文件夹是同一写法。
- **[x] ① 已修复** — 选曲改为按目录路径段取在库曲目；音乐页三个收目录的入口统一走 `MusicAudioIntake.importMusicFolder`，已登记的重扫。生成歌单时目录已在某个递归来源之内的，重扫那个来源，不另建嵌套来源。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/music_folder_playlist_db_test.dart`（真原生扫描 + 真来源登记）。
- **备注**：来源关掉「含子文件夹」时照该设置扫描，子目录里没被任何来源扫过的文件不会进歌单。
