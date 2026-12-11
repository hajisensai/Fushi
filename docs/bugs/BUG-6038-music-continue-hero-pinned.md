## BUG-6038 · 音乐曲库各分区的「继续收听」钉在列表上方，不随内容滚动
- **报告**：2026-12-10（用户：曲库的歌曲 / 专辑 / 艺人 / 歌单 / 作品里「继续收听」那一行钉在上面，网格在它下面滚；书架、视频、游戏库和音乐推荐页都是随内容滚的）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/music/music_library_page.dart` 修前 `_buildMastheadPage`（:1377-1402）与 `_buildClassicPage`（:1533-1544）把主卡排在页面 Column 里、分区滚动视图（`Expanded(sections)`）的上方，只有推荐页在重设计外壳下经 `recommendLeading`（:1290-1297）把主卡交给推荐列表当首块；曲库各分区的滚动视图没有接首块的入口。
- **[x] ① 已修复**：主卡不再排在页面 Column 里，统一作为当前分区滚动视图的首块（`leading`）：`MusicStyledCollection.leading`（专辑 / 光盘网格、艺人、歌单色块 / 行）、`MusicTrackList.leading`（歌曲）、墨水屏的艺人 / 歌单分组列表、Apple 歌单列表、带账号歌单的列表；没有滚动视图的空态（无歌单 / 作品 / 光盘 / 空库）主卡排在顶上、占位语居中在下方。推荐页在两种外壳下都走同一个 `leading`。
- **[x] ② 已加自动化测试**：`fushi/test/pages/music/music_continue_listening_test.dart`「「继续收听」在曲库各分区是列表首块、随内容一起滚」：专辑 / 歌曲 / 艺人分区主卡与条目在同一个纵向 `Scrollable` 里且排在条目前；歌单 / 作品空态主卡在占位语上方。
- **备注**：
