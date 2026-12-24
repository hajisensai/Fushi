## BUG-6450 · 本地季目录里的集让新一季的发布被误判为已有
- **报告**：2026-12-24（#5764 审查）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/download/video_library_presence.dart` 的 `_fileReleaseKey`（修前 131 行）只看文件名、缺省第 1 季，`Season 2/` 下的 1..12 集被当成第 1 季发布编号的锚点，全部指向第 2 季。第 1 季只有 1..3 集时，新发布的 S01E04 被换算成 S02E04，判为已有而不下载。
- **[x] ① 已修复** — 本地文件用 `localEpisodeOfPath` 的带来源季集键；写明季号的编号只在那一季找锚点，没写季号的只在同样没写季号的文件名里找，且它们都来自同一个季目录时才用。发布侧仍只看发布标题：标题没有目录可看。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_library_presence_directory_season_test.dart`、`video_library_presence_test.dart`。
- **备注**：
