## BUG-5981 · data_root_migrator_test 用宿主 p.join 拼盘符路径，Linux 上与根外规范形对不上
- **报告**：2026-12-08（PR #5026 的 local_gate 在 self-linux 上红）
- **真实性**：✅ 真 bug（测试夹具错）。`fushi/test/storage/data_root_migrator_test.dart` 用宿主 `p.join('E:', 'anime', 'Bk.mkv')` 拼外部视频路径再断言读回原样；盘符路径的库内规范形与宿主无关、一律反斜杠（`packages/fushi_core/lib/src/storage/stored_path.dart` `_windowsDriveAbsolute` 分支），POSIX 上 `p.join` 得 `E:/anime/Bk.mkv`、读回 `E:\anime\Bk.mkv` 必红；Windows 上 `p.join('E:', …)` 得盘符相对路径，只是碰巧对上。
- **[x] ① 已修复** — 夹具改用规范形常量 `_externalVideo = r'E:\anime\Bk.mkv'`（PR #5026）
- **[x] ② 已加自动化测试** — `fushi/test/storage/data_root_migrator_test.dart` 本身即守卫，dist 的 Linux worker 跑它
- **备注**：
