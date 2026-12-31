## BUG-6973 · 音乐歌词页查词弹窗逐层关或滑动关掉后不续播
- **报告**：2026-12-31（审查 PR #5984 时沿代码路径发现，非用户上报）
- **真实性**：✅ 真 bug（沿代码路径确认）。`fushi/lib/src/pages/implementations/music/music_lyrics_page.dart` 把查词暂停的放手只写在 `clearDictionaryResult()` 覆写里，而 `dismissTopPopup()`（弹窗外横滑关一层，`fushi/lib/src/pages/base_source_page.dart` 的 `onSwipeDismiss`）关到最后一层走 `_dismissPopupAt(0)` → `onAllPopupsDismissed()`，不经过它：弹窗关净后「查词时暂停」一直按着，音乐不续播。把动画里的 Esc 改成逐层关之后，同一缺口会落到 Esc 上。
- **[x] ① 已修复** — 放手收进唯一的关栈汇聚点 `onAllPopupsDismissed()`，删掉 `clearDictionaryResult()` 覆写；换词改走 `prunePopupStack(0)`（只收回热槽、不算关查词），不再借 `dismissTopPopup()` 收栈。
- **[x] ② 已加自动化测试** — `fushi/test/pages/music_lyrics_page_test.dart`「全屏动画点字查词；Esc 逐层关弹窗并续播、再退出动画」：查词暂停 → 换词仍暂停 → 逐层关净续播 → 再按退出动画。
- **备注**：阅读器的同类缺口（选区 / 锚点句只在 `clearDictionaryResult()` 收尾）由 BUG-6883 收进 `onAllPopupsDismissed()`。
