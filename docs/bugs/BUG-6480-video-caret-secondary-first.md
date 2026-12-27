## BUG-6480 · 播放中进选词光标先落在副字幕
- **报告**：2026-12-25（应用内反馈 OOoGty32di：手机触控板长按进入选词，光标先落在副字幕，下滑才到主字幕）
- **真实性**：✅ 真 bug（主字幕开了模糊 / 隐藏时）。`fushi/lib/src/pages/implementations/video_fushi/subtitle_caret.part.dart`
  的 `_enterSubtitleCaret` 先取锚点、后暂停。播放中主字幕还遮着：模糊的字符在登记表里标 `blurred`、隐藏的根本不登记
  （`fushi/lib/src/media/video/video_subtitle_overlay.dart` 的 `_caretAnchorEntry` / `registerHits: !hidden`），锚点只能
  回退到副字幕；暂停落地后主字幕显形、登记表重建，光标仍按旧下标钉在原处。键盘 Enter、手柄查词、手机触控板共用这个
  入口，都会遇到。主字幕没开遮蔽时不是这个成因，反馈人还没说明是否开了。
- **[x] ① 已修复** — 会话先于锚点：先按住播放并开光标会话，光标会话和查词浮层一样算「用户在看」
  （文本字幕层与图形字幕遮蔽层都收 `_hasVisiblePopup || _videoCaretActive`），不等播放器异步暂停落地主字幕就让位；
  下一帧登记表重建后再取锚点，取不到就放手暂停并提示。进入、换句重锚、空档后重锚收成同一个 `_anchorSubtitleCaret`。
  进入改成返回 `Future<bool>`，手柄查词的第一下按键与触控板的回报都等它落到字上。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_subtitle_caret_test.dart`：真字幕层在「仍报在播」下开会话，
  模糊 / 隐藏两种遮蔽的锚点都落主字幕；页面的先后顺序与唯一锚点入口走源码接线守卫。
- **备注**：没有在 macOS 真机上复核光标环在新绘制下的清晰度。
