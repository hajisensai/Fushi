## BUG-6487 · 音乐「顺序播放」与「列表循环」是同一个图标，插件页「随机播放」也画成循环
- **报告**：2026-12-25（用户：应用内反馈 E6JyQQf6Qy，拍板台 E6JyQQf6Qy-playlist）
- **真实性**：✅ 真 bug。「循环模式 → 图标」在三处各写了一份，都把 `off`（顺序播放）与 `all`（列表循环）映射成 `FushiIcons.repeat`，只靠选中高亮区分：`fushi/lib/src/pages/implementations/music/music_now_playing_bar.dart:470`、`music_queue_panel.dart:371`、`music_lyrics_page_apple.part.dart:627`。同一类错图标还有四颗「随机播放」按钮用了 `FushiIcons.repeat`：`music_plugin_detail_pages.dart:614` / `:1136` / `:1289`、`music_plugin_pages.dart:2889`（行号为修复前）。
- **[x] ① 已修复** — 新增语义图标 `FushiIcons.playInOrder`（Apple 字形 `arrow_right_to_line`），模式 → 图标 / 文字只剩 `music_play_mode_face.dart` 一份，三处都读它；四颗「随机播放」改回 `FushiIcons.shuffle`。
- **[x] ② 已加自动化测试** — `fushi/test/pages/music/music_play_mode_icons_test.dart`（四种模式两两不同；音乐页不许再自己映射、随机播放不许画循环图标）、`music_queue_panel_test.dart`「循环键：顺序播放与列表循环是两个图标」。
- **备注**：歌词页 A-B 循环用 `FushiIcons.repeat` 是对的，不在此列。
