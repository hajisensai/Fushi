## BUG-6462 · 手动指定季集对话框替没绑上的文件选了第一集，直接保存会钉错
- **报告**：2026-12-24（#5764 第二轮审查）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/video/metadata/video_episode_binding_dialog.dart` 的 `_VideoEpisodeBindingDialogState`：文件没绑上、或原来指定的编号已不在卡片上时，初值退成该季第一集，保存按钮照样可按；用户打开看一眼就按保存，文件被钉到第 1 集。
- **[x] ① 已修复** — 初值只取「文件现在绑的、而且还在卡片里」的那一集；没有就不选中任何集，保存按钮不可用。换季同样要重新选集。
- **[x] ② 已加自动化测试** — `fushi/test/pages/video_episode_binding_dialog_test.dart`「不替用户选集，选了才能保存」三条。
- **备注**：
