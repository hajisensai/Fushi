## BUG-5618 · 音乐页滚轮滚动掉帧：播放条每个位置采样整条重建、内嵌封面两段式建与原图取色、滚动中的悬停反馈
- **报告**：2026-11-29（用户：「音乐滚动有点卡」——Windows 桌面、200% 缩放、鼠标滚轮滚音乐页掉帧）
- **真实性**：✅ 真 bug（沿真实代码路径定位，组件测试量化了改前改后的重建次数；本机没有带真实曲库的数据根，Windows 真窗口帧时探针排队没跑上，见备注）。滚动帧里挤进了与滚动无关、本可省掉的 UI 线程工作，四处：
  1. **播放中底部播放条每个位置采样整条重建**：mpv `time-pos` 每个采样 → `MusicPlayerEngine` 通知（`fushi/lib/src/media/music/music_player_engine.dart:1329` 位置分支无条件 `notifyListeners`）→ `MusicSession._onEngineChanged` 转发（`music_session.dart:449`）→ `MusicNowPlayingBar` 的 `ListenableBuilder` 对会话每次通知都整条重建（`music_now_playing_bar.dart:59`）：局部主题 `ThemeData.copyWith`、取色配色、封面（含同步 `existsSync`）、按钮组。进度环本来就按自己的定时器读位置，这些重建全是白做。播放条挂在首页所有 tab 上，边听歌边滚音乐页时每个采样都插一次。组件测试实测：40 次位置采样 → 播放条整条重建 40 次。
  2. **内嵌封面的专辑每滚进一格建两遍、原图解码取色、缓存淘汰后换 key**：`MusicCoverTintSource`（`music_cover.dart:335`）与 `MusicCover`（`music_cover.dart:216`）先 `FutureBuilder` 等字节（首帧按无图建整块色块，字节到了再整块重建），取色用 `MemoryImage(原图字节)`（`music_cover.dart:339`，原尺寸解码整张内嵌大图）；字节缓存只留 64 张，淘汰后 `MemoryImage` key 换了，滚回来重读文件、重解码、重取色。`MusicCoverPalette`（`music_detail_chrome.dart:102`）同样。
  3. **专辑墙每建一格扫一遍全库曲目再排序**：`MusicLibrarySnapshot.tracksOfAlbum`（`music_library_data.dart:91`）是 O(全库曲目数) + 排序，`_AlbumsView._cell` 每格调一次。
  4. **滚动中的悬停反馈**：`FushiHoverLift._onScrollNotification`（`fushi_hover_lift.dart:360`）每帧落位、下一帧又置位，指针底下那张卡滚动全程逐帧整卡重建（`:381` / `:384`）；音乐曲目行 `MusicTrackRowSurface` 的悬停铺色（`music_track_row_surface.dart:402` / `:474`）完全不看滚动，指针不动时每一行经过都整行重建、取色、起铺色 / 抬起 / 偏转缓动。根部滚轮补间（`DrivenScrollActivity`）期间 Flutter 会给内容挂 `IgnorePointer`，所以粗滚轮的补间段本身不触发；补间之外的滚动路径（高精度滚轮的同步位移、拖动 / 惯性收尾等）会触发。
- **[x] ① 已修复** —
  1. 引擎 / 会话加 `stateRevision`：只有位置往前走的采样照常通知（歌词、进度类监听方要它），但不升修订号；时长变化、恢复落点等仍算状态变化。播放条改成按「会话修订号 + 听书在不在播 + 媒体会话归属」指纹判断，指纹没变不重建。
  2. 内嵌封面一律用按音频路径判等、按显示 / 取色尺寸解码的 `ResizeImage(MusicEmbeddedCoverImage)`，同步给出：取色源、`MusicCoverPalette`、`MusicCover` 都不再有 `FutureBuilder` 两段式建、不再原图解码，图片缓存与取色缓存的 key 不随字节缓存淘汰而变；`musicCoverImageProvider` 封面文件不在时与 `MusicCover` 一样退回内嵌封面。
  3. `tracksOfAlbum` 改查快照上懒建一次的「专辑 → 排好序的曲目」表（仍返回新列表）。
  4. 新增 `FushiScrollMotion`（`fushi/lib/src/utils/components/fushi_scroll_motion.dart`）：一个 `ScrollNotificationObserver` 一份的「正在滚动」判据，只认带位移的 `ScrollUpdateNotification`，滚动全程只在起止各通知一次。`FushiHoverLift` 与 `MusicTrackRowSurface` 都读它：滚动中悬停真值照记，外观不变就不重建；停稳后指针底下那张 / 那行照常抬起 / 铺色。
- **[x] ② 已加自动化测试** —
  - `fushi/test/pages/music/music_now_playing_bar_position_rebuild_test.dart`：位置采样不升引擎 / 会话修订号但照常通知；40 次采样后播放条重建 ≤ 1 次（改前 40 次），暂停照常重建。
  - `fushi/test/pages/music/music_cover_embedded_provider_test.dart`：内嵌封面取色源按音频路径判等、按取色尺寸解码、首帧同步给出且只建一次；`MusicCover` 内嵌封面按显示尺寸解码；封面文件缺失退回内嵌封面。
  - `fushi/test/widgets/fushi_scroll_motion_hover_test.dart`：根部滚轮补间下连续拨轮，曲目行在计数窗口内 0 次重建、0 帧铺色，停稳后指针下那行铺色；卡片 builder 滚动中不重跑、停稳后抬起；`FushiScrollMotion` 起止只翻转两次。
  - `fushi/test/widgets/fushi_hover_lift_test.dart` 的源码守卫扩到 `fushi_scroll_motion.dart`（两份都不许认 `ScrollStart` / `ScrollEnd`）。
- **备注**：滚轮补间本身（`smooth_wheel_scroll.dart`）由委托方另行重写，本修复没碰。真实帧时没量到：本机各数据根都没有音乐库，合成夹具（240 张专辑，一半只有内嵌封面）的 Windows 帧时探针在 heavy 租约上排队 15 分钟未开跑，已撤回；要量就在带真实曲库的机器上用 profile 包跑帧时探针（`library_scroll_perf_itest.dart` 同款做法，音乐页 + 播放中各一轮）。
