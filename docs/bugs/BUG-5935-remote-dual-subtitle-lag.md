## BUG-5935 · remote-dual-subtitle-lag
- **报告**：2026-12-03（用户：GitHub issue #4861，Android 遥控 Mac 播放，Interconnect）
- **真实性**：✅ 真 bug。电脑端开了副字幕后，手机遥控页卡到 2～5 秒一帧（YouTube fr-auto + en、本地电影 fr + en 都必现），关副字幕立刻恢复；电脑端播放不受影响。
  根因：遥控页每次 `build` 都调 `_projectTranscript()`（`fushi/lib/src/pages/implementations/video_remote_page.dart:2170`，修复前），
  对每句主轨扫一遍整条副轨找时间重叠（O(主 × 副)，两条各一千多句就是上百万次 Map 取值 + 类型转换）。电脑端每秒推一次状态、每换一句 / 每动一次查词光标
  （`caret`）立即推（`fushi/lib/src/sync/video_remote_host.dart:625-641`），手机本地 250 ms 时钟换句也 `setState`，每次重建都整轨重配对；只有主轨时副轨为空，
  所以完全不卡。同一根因的第二个后果：每次 build 都交给字幕列表一个新 `lines` 列表，`VideoRemoteTranscriptView.didUpdateWidget`
  （`fushi/lib/src/pages/implementations/video_remote/video_remote_transcript_view.dart:176-177`）按列表身份判成「换了一份字幕」，每次推送都清行 key、无动画跳回当前句。
  同类（逐句扫另一整条轨）：字幕工作台 `_overlappingText`（`video_subtitle_studio_page.dart`，修复前 :270）、图形字幕时间表合并
  `mergeGraphicSubtitleTimingTables`（`player_decoded_subtitle_cues.dart`，每记一句边播句子就重算一次）、遥控页 `_loadFavorites` 逐 cue 扫收藏表。
- **[x] ① 已修复** — 新增唯一实现 `overlappingSubtitleSpans`（`fushi/lib/src/media/video/subtitle/subtitle_span_overlap.dart`，两轨按起点排序单趟扫描，
  O((主 + 副) log 副 + 输出)），遥控页 / 字幕工作台 / 图形字幕时间表合并三处都改用它。遥控页的展示索引 `_RemoteTranscriptIndex` 只在 `_cues` 换新列表时建一次
  （`_cues` / `_starred` 改为只整体替换的不可变值，按身份记忆），字幕与收藏都没变时交回同一个 `lines` 列表；当前句查找改扫索引里的整型起止数组；
  收藏回认改为先建 (正文, 起点) 集合。提交见 PR。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/subtitle/subtitle_span_overlap_test.dart`（与逐对定义在随机轨上逐项一致、首尾相接 / 零长 / 长句跨多句 / 顺序、
  2 万 × 2 万句单趟）；`fushi/test/pages/video_remote_phone_lifecycle_test.dart`「BUG-5935: dual subtitles pair once per subtitle load…」（真遥控页 + 假电脑：
  副轨挂到重叠主句下、同一会话的状态推送后字幕列表拿到的是同一个列表）。字幕工作台、图形字幕合并沿用既有测试回归。
- **备注**：未在真机（Android 遥控 + Mac 主机）复测原始卡顿路径；修复是纯计算 / 重建频率层面的，测试覆盖了配对结果与「推送不重算」。
