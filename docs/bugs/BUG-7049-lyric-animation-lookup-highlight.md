## BUG-7049 · lyric-animation-lookup-highlight
- **报告**：2027-01-01（应用内反馈 f7PbUcfto8：Windows，3.5.0-beta.42083，全屏歌词动画「群唱」点气泡里的词）
- **真实性**：✅ 真 bug（沿代码路径定位）。
  - 没有高亮：动画的文字是画布画的，不在网页里。`fushi/lib/src/pages/implementations/reader_fushi/lookup.part.dart` `_highlightAndShowPopup` 只会让网页选区高亮，动画显示时没有网页面，直接跳过；音乐歌词页同样没有标记的入口。
  - 弹窗位置不对：`fushi/lib/src/pages/implementations/reader_fushi_page.dart` `readerPopupVerticalWriting` 用歌词页的竖排设置决定弹窗放法，横排的气泡也按竖排放到词的左右；锚点停在点击的那个字，没有按查到的整词重算。
- **[x] ① 已修复** — 动画通过同一个查词联络口（`LyricVisualizerLookupLink`）既报命中也收标记：查到几个字就在气泡里画几个字的底色，并交回整词的位置；弹窗按这个位置、按横排放。换词、关弹窗时清掉标记。阅读器歌词动画与音乐歌词页两处都接上。
- **[x] ② 已有自动化测试** — `fushi/test/media/music/visualizer/modes/cappella_visualizer_test.dart`（标记只盖查到的字、清得掉、位置与命中一致）、`fushi/test/media/audiobook/lyrics_mode_feedback_batch_test.dart`（动画显示时不按竖排放弹窗）。
- **备注**：没有在 Windows 真机上复测。
