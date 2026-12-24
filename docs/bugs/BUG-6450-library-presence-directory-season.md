## BUG-6450 · 本地季目录里的集让新一季的发布被误判为已有
- **报告**：2026-12-24（#5764 审查）
- **真实性**：✅ 真 bug，但触发面比审查推测的窄。`packages/fushi_engine/lib/media/video/download/video_library_presence.dart` 的 `_fileReleaseKey`（修前 131 行）把整条路径当成文件名解析：`Season 2/` 这种写法碰巧认得出，`Show 2/` 认不出、按第 1 季算。第 1 季只有 1..3 集、`Show 2/` 有 1..12 集时，新发布的 S01E04 被换算成 S02E04，判为已有而不下载。反过来，`2024年第2季/Show/` 这类归档目录会被当成第 2 季，已有的第 1 季会重复下载。
- **[x] ① 已修复** — 本地文件改用 `localEpisodeOfPath`；还没核对的目录线索，刮削把文件绑到了那一季就算核对过，同目录没绑上的文件随之生效。发布侧仍只看发布标题：标题没有目录可看。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_library_presence_directory_season_test.dart`。
- **备注**：
