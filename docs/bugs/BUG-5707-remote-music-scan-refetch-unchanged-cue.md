## BUG-5707 · remote-music-scan-refetch-unchanged-cue
- **报告**：2026-12-01（用户：架构重构 I5 复审，PR #4730）
- **真实性**：✅ 真缺口（性能）。远程音乐扫描每次都把**所有** CUE 的字节取回来，哪怕 CUE 与它覆盖的整轨都没变：`fushi/lib/src/media/music/music_library_scanner.dart` 远程扫描取字节处（`readMusicRemoteFiles` 的 CUE 分支）。跳不过去的根因在持久化：库里没记 CUE 文件本身——`cueSheetPath` 只在扫描批次的 wire 里（`packages/fushi_music/lib/src/scan_wire.dart:155`），不落库；`music_tracks.file_mtime_at` 存的是 max(音频, CUE) 的修改时刻，分不出是谁变了。Rust 远程游标的 Unchanged 判据只认整轨音频自身的 (mtime, size)（`native/fushi_music/src/remote.rs:583-585`），对 CUE 分轨没有「沿用已有分轨」的分支，所以不传 CUE 字节，分轨曲目会被当成消失。
- **[ ] ① 未修复** — 归架构重构**第 3 批**单次迁移（不能单独加 schema 台阶）。根本方案：
  1. 落库：扫描辅助文件表（或 `music_tracks` 旁表）记 CUE 路径、CUE 自身 mtime / size、它覆盖的整轨路径（一对多）。
  2. Rust 游标契约：known 集合按「整轨 + 覆盖它的 CUE」的 (mtime, size) 双版本判；两者都没变时对该整轨下的全部分轨沿用已有记录、直接回 `Unchanged`，不要 CUE 字节；任一变了才要字节、重切分轨。
  3. Dart 侧：远程扫描只取「新的 / 变了的」CUE 的字节，删掉每次全量取 CUE 的分支；本地扫描同一判据。
  4. 同一次迁移可顺带落「播放列表源文件变了就重导」要的列表文件 mtime / size——已拍板（`design-arch-i5-playlist-reimport`）并在第 7 批落地：v185 `music_playlist_file_imports` 记指纹，唯一判据 `musicPlaylistFileAutoImportAction`（`fushi/lib/src/media/music/music_local_playlists.dart`），扫描播放列表记录随之带列表文件字节数。
- **[ ] ② 未加自动化测试** — 随 ① 加：远程扫描第二遍对未变的 CUE 零次取字节、分轨曲目不消失（`fushi/test/media/music/music_remote_scan_test.dart`），Rust 游标单测覆盖 CUE 沿用 / 变更两支。
- **备注**：审计发现 remote-music-scan-refetch-cue-playlist（`docs/reviews/2026-11-28-architecture-audit/`，方案 I5）。播放列表那半已在 PR #4730 做完（导入过的列表不取字节）。
