## BUG-6867 · 歌词动画「群唱」一句唱完到下一句之间，顶上已滚走的旧消息闪回一下
- **报告**：2026-12-25（用户，附有声书两张截图）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_scene.dart` 的 `CappellaScene.advance` 每帧按消息此刻的高度调 `cappellaFitMessages` 重新裁剪；当前句唱完气泡缩小（或下一句更短）时总高变小，已滚走的旧消息又放得下、重新进场，下一句放大时再被挤走。同源的另一处：`cappella_messages.dart` 的 `cappellaMessageState` 只跟当前行比，句间空隙没有当前行，唱过的句子整屏变回 idle（变亮放大）又变暗。
- **[x] ① 已修复** — 场景记住还留着的最早一条，滚走的不再参与裁剪，只有往回跳、换视口尺寸、换配置才重算；唱过与否改按「起点已到的最后一行」判，空隙里只有最新一句是 idle，状态只单向走。
- **[x] ② 已加自动化测试** — `cappella_visualizer_test.dart`「BUG-6867 顺着播时滚走的消息不再回来；往回跳才重新出现」（旧代码上在 8300 ms 变红）与「message state and sent filtering」的空隙断言。
- **备注**：未在真机 / 真实 app 里录屏复看。
