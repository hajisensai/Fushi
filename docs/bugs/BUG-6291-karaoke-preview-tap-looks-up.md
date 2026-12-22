## BUG-6291 · 歌词页滑动预览后点字不跳行、变成查词
- **报告**：2026-12-22（集成 PR #5478 独立复审）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart` 把 `onVerticalDragCancel` 接到 `_resumeFollowing`。`DragGestureRecognizer` 的 `onCancel` 只在「这次按下没有成为拖动」时触发（点按、长按都会），且先于行的 `onTapUp`；已接受的拖动被打断走 `onEnd`。于是预览后点字时 `_preview` 已被清空，`_onRowTap` 走了 `tapLooksUp` 的查词分支。正式歌词页恒开 `tapLooksUp`，原用例没开，所以是绿的。
- **[x] ① 已修复** — 去掉 `onVerticalDragCancel` 绑定，预览只由点行、「回到当前行」和换时间轴结束。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/karaoke/karaoke_lyrics_view_test.dart`「tapLooksUp：预览后点在字上跳到该行、不查词；长按查词不退出预览」。
- **备注**：全仓其余拖动 / 长按取消回调逐个核过，都在没有进行中的拖动时直接返回，或只收起自己的临时预览，没有同类问题。
